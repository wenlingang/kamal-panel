require "open3"
require "tmpdir"
require "fileutils"

module KamalCli
  # The temp directory must be a complete kamal project layout, otherwise user hooks do not fire and
  # secrets report Secret not found.
  class Invocation
    DEFAULT_TIMEOUT = 10.minutes

    # Temp directory prefix. Deliberately distinct from Kamal::ConfigParser::TMPDIR_PREFIX
    # ("kamal-panel-parse")
    TMPDIR_PREFIX = "kamal-panel-run-"

    # After the subprocess exits, how long a grandchild is still allowed to keep holding the write
    # end of the pipe.
    READER_GRACE = 5

    MAX_OUTPUT_BYTES = 1_000_000
    TRUNCATED_NOTICE = "\n[面板] 输出过长，后续内容仅逐行推送，未计入摘要\n".freeze
    TIMEOUT_NOTICE = "\n[面板] 执行超时，已终止".freeze
    TIMEOUT_STATUS = 124

    # Terminal colours. Kamal prints its ERROR line in red even without a terminal, and the page and
    # the audit log would show the codes as "[31m".
    ANSI_SEQUENCE = /\e\[[0-9;]*[A-Za-z]/

    # Allowlist of environment variables the subprocess can see.
    ENV_ALLOWLIST = %w[
      PATH HOME LANG LC_ALL LC_CTYPE TZ TMPDIR
      GEM_HOME GEM_PATH BUNDLE_GEMFILE RUBYOPT RUBYLIB
      BUNDLE_PATH BUNDLE_WITHOUT BUNDLE_DEPLOYMENT BUNDLE_APP_CONFIG
    ].freeze

    def initialize(managed_app, timeout: DEFAULT_TIMEOUT)
      @managed_app = managed_app
      @timeout = timeout
    end

    # The ssh-agent used by the most recent run.
    attr_reader :agent

    def run(args, &block)
      Dir.mktmpdir(TMPDIR_PREFIX) do |dir|
        write_project_files(dir)

        # ensure will not run, and the remaining orphaned agent will forget the key by itself after
        # this time limit.
        Agent.with(private_key, lifetime: timeout.to_i + 60) do |agent|
          @agent = agent
          execute(dir, agent.auth_sock, args, &block)
        end
      end
    end

    private
      attr_reader :managed_app, :timeout

      def private_key
        managed_app.ssh_credential&.value or raise ArgumentError, "该应用未配置 SSH 私钥"
      end

      def config_file_path(dir)
        File.join(dir, "config", "deploy.yml")
      end

      def write_project_files(dir)
        FileUtils.mkdir_p(File.join(dir, "config"))
        File.write(config_file_path(dir), managed_app.config_yaml)

        if managed_app.destination.present?
          overlay = managed_app.destination_config_yaml.presence || "{}"
          File.write(File.join(dir, "config", "deploy.#{managed_app.destination}.yml"), overlay)
        end

        write_dot_kamal(dir)
      end

      def write_dot_kamal(dir)
        dot_kamal = File.join(dir, ".kamal")
        FileUtils.mkdir_p(dot_kamal, mode: 0o700)

        secrets = secrets_common_content
        if secrets.present?
          File.write(File.join(dot_kamal, "secrets-common"), secrets)
          File.chmod(0o600, File.join(dot_kamal, "secrets-common"))
        end

        hooks = managed_app.kamal_hooks_scripts
        return if hooks.empty?

        hooks_dir = File.join(dot_kamal, "hooks")
        FileUtils.mkdir_p(hooks_dir, mode: 0o700)

        hooks.each do |name, body|
          # when File.join is called once there is no globbing/escaping, because it cannot possibly
          # contain "/".
          path = File.join(hooks_dir, name)
          File.write(path, body)
          File.chmod(0o700, path)
        end
      end

      # secrets-common has two sources: the free text of the app itself, and (if chosen)
      def secrets_common_content
        free_text = managed_app.kamal_secrets.presence
        line = registry_secret_line

        return free_text if line.nil?
        return "#{line}\n" if free_text.nil?

        separator = free_text.end_with?("\n") ? "" : "\n"
        "#{free_text}#{separator}#{line}\n"
      end

      def registry_secret_line
        return @registry_secret_line if defined?(@registry_secret_line)

        credential = managed_app.registry_credential
        env = managed_app.parsed_config.registry_password_env
        @registry_secret_line =
          if credential && env.present?
            # Same pin as RegistryProbe: deploy.yml can come from the repository (config from Git),
            # the credential is bound by an admin. Pointing registry.server elsewhere would make `kamal deploy` run
            # `docker login <that host>` with the password. A credential without a recorded server
            # can't be pinned and keeps working as before.
            if credential.server.present? && !RegistryProbe.new(managed_app).credential_pinned?
              raise ArgumentError, "registry 凭据登记的地址（#{credential.server}）与 deploy.yml 的 registry.server 不一致，已拒绝把密码交给它"
            end

            "#{env}='#{credential.value}'"
          end
      end

      def child_env(auth_sock)
        ENV_ALLOWLIST.index_with { |key| ENV[key] }.compact.merge("SSH_AUTH_SOCK" => auth_sock)
      end

      def execute(dir, auth_sock, args, &block)
        cmd = [ "kamal", *args, "--config-file", config_file_path(dir) ]
        cmd += [ "--destination", managed_app.destination ] if managed_app.destination.present?

        output = +""
        status = nil
        block_error = nil

        # pgroup: true — the subprocess makes itself a process group.
        Open3.popen2e(child_env(auth_sock), *cmd,
                      chdir: dir, unsetenv_others: true, pgroup: true) do |stdin, out, wait_thread|
          # the hole of "write blocking". The place that really has to write something (ssh-add) is
          # time-limited separately in Agent.
          stdin.close

          reader = Thread.new do
            Thread.current.report_on_exception = false

            begin
              out.each_line do |line|
                line = line.scrub.gsub(ANSI_SEQUENCE, "")
                append_output(output, line)

                begin
                  block&.call(line.chomp)
                rescue StandardError => e
                  block_error = e
                  break
                end
              end
            rescue IOError, Errno::EIO
            end

            if block_error
              signal_group(wait_thread.pid, "KILL")
              begin
                out.read
              rescue IOError, Errno::EIO, Errno::EBADF
                nil
              end
            end
          end

          unless wait_thread.join(timeout)
            signal_group(wait_thread.pid, "KILL")
            wait_thread.join
            finish_reader(reader, out)
            return { status: TIMEOUT_STATUS, output: output + TIMEOUT_NOTICE }
          end

          finish_reader(reader, out)
          status = exit_status(wait_thread.value)
        end

        raise block_error if block_error

        { status: status, output: output }
      end

      # -pid is "this group". When the process group cannot be obtained, fall back to killing only the direct child, which is better than not killing.
      def signal_group(pid, name)
        Process.kill(name, -Process.getpgid(pid))
      rescue Errno::ESRCH, Errno::EPERM, RangeError
        begin
          Process.kill(name, pid)
        rescue Errno::ESRCH
          nil
        end
      end

      # reader.join must not be unbounded.
      def finish_reader(reader, out)
        return if reader.join(READER_GRACE)

        begin
          out.close
        rescue IOError
          nil
        end

        return if reader.join(READER_GRACE)

        # a thread still invoking the caller block would outlive this call.
        reader.kill
        reader.join
      end

      def append_output(buffer, line)
        return if buffer.bytesize >= MAX_OUTPUT_BYTES

        buffer << line
        buffer << TRUNCATED_NOTICE if buffer.bytesize >= MAX_OUTPUT_BYTES
      end

      def exit_status(process_status)
        process_status.exitstatus || (process_status.termsig ? 128 + process_status.termsig : 1)
      end
  end
end

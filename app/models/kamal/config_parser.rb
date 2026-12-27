require "open3"
require "digest"
require "json"
require "tmpdir"
require "pathname"
require "net/ssh/proxy/jump"
require "resolv"

# Parse deploy.yml in a restricted subprocess.
class Kamal::ConfigParser
  class ParseError < StandardError; end

  DEFAULT_TIMEOUT = 5.seconds
  SCRIPT = Rails.root.join("bin/parse_deploy_config").to_s
  TMPDIR_PREFIX = "kamal-panel-parse"

  # A "/" or ".." in destination means arbitrary file write + arbitrary .yml evaluated by ERB.
  DESTINATION_FORMAT = /\A(?!-)[a-zA-Z0-9_-]{1,63}\z/

  SERVICE_FORMAT = DESTINATION_FORMAT

  # ssh.proxy: optional "user@" + host (the Kamal::HostSpec::NAME character set) + optional ":port".
  PROXY_FORMAT = /\A(?:(?<user>(?!-)[A-Za-z0-9_.-]{1,64})@)?(?<host>(?!-)[A-Za-z0-9_.-]{1,255})(?::(?<port>[0-9]{1,5}))?\z/

  PORT_FORMAT = /\A[1-9][0-9]{0,4}\z/

  # A proxy.hosts entry: a domain name, optionally "*."-prefixed (kamal-proxy wildcard routing).
  DOMAIN_FORMAT = /\A(?:\*\.)?(?!-)[A-Za-z0-9-]{1,63}(?:\.(?!-)[A-Za-z0-9-]{1,63})*\z/

  def self.call(yaml:, destination: nil, destination_yaml: nil, timeout: DEFAULT_TIMEOUT)
    new(yaml:, destination:, destination_yaml:, timeout:).call
  end

  def self.script_digest = @script_digest ||= Digest::SHA256.file(SCRIPT).hexdigest

  def initialize(yaml:, destination:, destination_yaml:, timeout:)
    @yaml = yaml
    @destination = destination
    @destination_yaml = destination_yaml
    @timeout = timeout
  end

  def call
    # Checked before the cache too: a cached result must never let an invalid destination through.
    validate_destination! if destination.present?

    # deep_dup: build_ssh_options below rewrites a key, and the cached Hash must stay as stored.
    result = cached_subprocess_result.deep_dup

    validate_service!(result["service"])
    result["ssh_options"] = build_ssh_options(result["ssh_options"])
    validate_hosts!(result)
    validate_proxy_hosts!(result)

    Kamal::ParsedConfig.new(result)
  end

  private
    attr_reader :yaml, :destination, :destination_yaml, :timeout

    # Every collection round (status poll, metrics) parses the app's deploy.yml, and each parse is a
    # fresh Ruby process loading Kamal: ~0.7s of CPU. With a dozen apps that is a third of a core
    # spent re-deriving the same answer, on a host that usually runs production apps too. So a
    # successful subprocess result is cached by content digest: the same YAML parses once per TTL.
    #
    # Only successes are cached; errors and timeouts re-run every time, so a fixed config shows up
    # on the next round. The TTL (config.x.deploy_config_parse_cache_ttl) bounds how long ERB whose
    # output changes over time (ENV, the clock) can stay stale; nil turns the cache off (test env).
    # The Kamal version and the parsing script are part of the key, so upgrading either re-parses
    # everything: the cache outlives the container, and a result written by an older panel lacks the
    # fields the script has learned to emit since.
    def cached_subprocess_result
      ttl = Rails.configuration.x.deploy_config_parse_cache_ttl
      return subprocess_result unless ttl

      key = result_cache_key
      cached = Rails.cache.read(key)
      return cached if cached.is_a?(Hash)

      subprocess_result.tap { |result| Rails.cache.write(key, result, expires_in: ttl) }
    end

    def subprocess_result
      Dir.mktmpdir(TMPDIR_PREFIX) do |dir|
        write_config_files(dir)

        result = JSON.parse(run_subprocess(dir))
        raise ParseError, result["error"] unless result["ok"]

        result
      end
    rescue JSON::ParserError => e
      raise ParseError, "子进程返回了无法解析的输出：#{e.message}"
    end

    def result_cache_key
      # The gem's version, not Kamal::VERSION: Kamal:: is also this app's autoloaded namespace, so a
      # code reload in development drops the constant while `require "kamal/version"` won't run again.
      kamal_version = Gem.loaded_specs["kamal"]&.version.to_s

      # NUL-separated for the same reason as ManagedApp#app_hosts_cache_key: no field boundary
      # shift can make two different inputs concatenate to the same string.
      digest = Digest::SHA256.hexdigest(
        [ kamal_version, self.class.script_digest, yaml, destination, destination_yaml ].map(&:to_s).join("\u0000")
      )

      "kamal_config_parser/result/#{digest}"
    end

    def write_config_files(dir)
      config_path(dir).write(yaml)

      return if destination.blank?

      validate_destination!
      destination_path(dir).write(destination_yaml.presence || "{}")
    end

    def validate_destination!
      return if destination.is_a?(String) && destination.match?(DESTINATION_FORMAT)

      raise ParseError, "destination 不合法：只能是字母、数字、下划线或连字符组成的短标识符（最多 63 个字符），" \
                         "不能包含路径分隔符或点"
    end

    def validate_service!(service)
      # Same as validate_destination!: public API, so we cannot assume the caller can supply a valid
      # String.
      return if service.is_a?(String) && service.match?(SERVICE_FORMAT)

      raise ParseError, "service 不合法：只能是字母、数字、下划线或连字符组成的短标识符（最多 63 个字符），" \
                         "不能包含路径分隔符或点"
    end

    def config_path(dir)
      Pathname.new(dir).join("deploy.yml")
    end

    # The host names in servers: come from a deploy.yml the user pasted, and Kamal only validates
    # the String/Hash shape.
    def validate_hosts!(result)
      hosts = Array(result["app_hosts"]).dup
      hosts << result["primary_host"] if result["primary_host"]
      Array(result["roles"]).each { |role| hosts.concat(Array(role["hosts"])) }
      # Accessory hosts end up in the same places as app hosts (prune runs on them, the actions
      # tab lists them), so they get the same allowlist.
      Array(result["accessories"]).each { |accessory| hosts.concat(Array(accessory["hosts"])) }

      hosts.uniq.each do |host|
        spec = Kamal::HostSpec.parse(host)

        unless spec
          raise ParseError, "servers 里的主机名/IP 不合法（#{host.inspect}）：只能写 host、user@host、" \
                             "host:port、user@host:port（host 是 IPv4 或主机名：字母、数字、点、下划线、" \
                             "连字符，不能以连字符开头），或 IPv6 地址（\"::1\"、\"[::1]\"、\"[::1]:2222\"；" \
                             "Kamal 解析不了 IPv6 前面带 user@ 的写法）"
        end

        # SSHKit lets ssh.port (Kamal always sets it, 22 by default) override the port written on the
        # host, so Kamal connects to ssh.port whatever servers: says. Connecting elsewhere would make
        # the panel watch a different machine than the one Kamal deploys to.
        ssh_port = result["ssh_options"]["port"]
        if spec.port && spec.port != ssh_port
          raise ParseError, "servers 里的 #{host.inspect} 写了端口 #{spec.port}，但 Kamal 实际会用 ssh.port" \
                             "（#{ssh_port}）连接，写在主机上的端口不生效。请把端口写到 ssh.port，" \
                             "或去掉主机上的端口。"
        end
      end
    end

    # proxy.hosts / proxy.host end up in <a href="https://..."> on the app page, so they must be plain
    # domain names (optionally a leading "*." wildcard) — never a scheme, path or anything else.
    def validate_proxy_hosts!(result)
      Array(result["roles"]).each do |role|
        Array(role.dig("proxy", "hosts")).each do |domain|
          next if domain.is_a?(String) && domain.match?(DOMAIN_FORMAT)

          raise ParseError, "proxy.hosts 里的域名不合法（#{domain.inspect}）：只能是域名" \
                             "（字母、数字、点、连字符，可选 *. 通配前缀），不能带协议、端口或路径"
        end
      end
    end

    def build_ssh_options(raw_ssh_options)
      if raw_ssh_options["proxy_command_present"]
        raise ParseError, "ssh.proxy_command 不受支持：面板拒绝执行配置文件里指定的本地命令。" \
                           "如果需要经跳板机连接，请改用 ssh.proxy（格式：[user@]host[:port]，仅支持单跳）。"
      end

      {
        "user" => raw_ssh_options["user"],
        "port" => build_port(raw_ssh_options["port"]),
        "proxy" => build_proxy(raw_ssh_options["proxy"])
      }
    end

    def build_port(raw_port)
      str = raw_port.to_s

      unless PORT_FORMAT.match?(str) && str.to_i.between?(1, 65535)
        raise ParseError, "ssh.port 不合法：只能是 1-65535 之间的纯数字端口号（当前值：#{raw_port.inspect}）"
      end

      str.to_i
    end

    def build_proxy(proxy_spec)
      return nil if proxy_spec.blank?

      raise ParseError, "ssh.proxy 不合法：只支持单跳跳板机，不能包含逗号" if proxy_spec.include?(",")

      unless PROXY_FORMAT.match?(proxy_spec)
        raise ParseError, "ssh.proxy 不合法：格式必须是 [user@]host[:port]，" \
                           "且只能使用字母、数字、点、下划线、连字符"
      end

      jump_spec = proxy_spec.include?("@") ? proxy_spec : "root@#{proxy_spec}"
      Net::SSH::Proxy::Jump.new(jump_spec)
    end

    def destination_path(dir)
      path = config_path(dir).sub_ext(".#{destination}.yml")
      expected_dir = Pathname.new(dir).expand_path

      unless path.expand_path.dirname == expected_dir
        raise ParseError, "destination 解析出的路径超出了临时目录范围，已拒绝"
      end

      path
    end

    def command
      [ RbConfig.ruby, SCRIPT ]
    end

    def child_env
      KamalCli::Invocation::ENV_ALLOWLIST.index_with { |key| ENV[key] }.compact
    end

    def run_subprocess(dir)
      input = JSON.generate(config_file: config_path(dir).to_s, destination: destination.presence)
      stdout = nil

      # deploy.yml runs as ERB here, so the child must not inherit SECRET_KEY_BASE, AR_ENCRYPTION_*
      # or anything else the web process holds.
      Open3.popen3(child_env, *command, unsetenv_others: true) do |stdin, out, err, wait_thread|
        # If either side exceeds the pipe buffer it blocks the parent process, and that block
        # happens before join(timeout) takes effect, so the hard timeout cannot stop it.
        stdin_writer = Thread.new do
          stdin.write(input)
        rescue Errno::EPIPE
          nil
        ensure
          stdin.close
        end

        stdout_reader = Thread.new do
          out.read
        rescue IOError
          nil
        end
        stderr_reader = Thread.new do
          err.read
        rescue IOError
          nil
        end

        unless wait_thread.join(timeout)
          Process.kill("KILL", wait_thread.pid)
          wait_thread.join
          stdin_writer.kill
          stdout_reader.kill
          stderr_reader.kill
          raise ParseError, "解析超时（#{timeout} 秒）。deploy.yml 中可能有耗时的 ERB。"
        end

        stdin_writer.join
        stdout = stdout_reader.value
        stderr = stderr_reader.value

        if stdout.blank?
          raise ParseError, "解析子进程无输出。stderr: #{stderr.truncate(500)}"
        end
      end

      stdout
    end
end

require "json"
require "shellwords"

module Collectors
  # One command per ManagedApp x host, fetching all of that app's containers.
  class ContainerCollector
    # The message written to observations.error when docker ps works but not a single line can be
    # understood.
    UNPARSEABLE_OUTPUT_MARKER = "输出无法解析".freeze

    def self.unparseable_output_error(line_count)
      "docker ps #{UNPARSEABLE_OUTPUT_MARKER}（#{line_count} 行全部解析失败），详情见日志"
    end

    # docker itself refused to answer, for one of these reasons (FailureDiagnosis keys): the host is
    # reachable and we know what is wrong with it, so say that instead of "could not be parsed".
    DOCKER_PROBLEMS = %w[docker_missing docker_permission docker_daemon_down].freeze
    DOCKER_PROBLEM_ERROR = /\Adocker ps \[(#{DOCKER_PROBLEMS.join("|")})\]/

    def self.docker_problem_error(key, output) = "docker ps [#{key}]: #{output.strip}"

    # The key in a stored observations.error, nil when the error is something else.
    def self.docker_problem_in(error) = error.to_s[DOCKER_PROBLEM_ERROR, 1]

    # Which wording fits a set of failed observations: "docker_unavailable" or "unparseable" when
    # every host answered over SSH, else "unreachable".
    def self.failure_badge(errors)
      return "docker_unavailable" if errors.all? { |error| docker_problem_in(error) }
      return "unparseable" if errors.all? { |error| docker_problem_in(error) || error.to_s.include?(UNPARSEABLE_OUTPUT_MARKER) }

      "unreachable"
    end

    # labels flattened into a comma-joined string cannot be reliably split back, and
    # service/destination have no character-set restriction.
    DOCKER_FORMAT_TEMPLATE = '{"name":{{json .Names}},"state":{{json .State}},' \
                             '"status":{{json .Status}},"role":{{json (.Label "role")}},' \
                             '"destination":{{json (.Label "destination")}}}'

    def self.call(managed_app)
      new(managed_app).call
    end

    def initialize(managed_app)
      @managed_app = managed_app
      @observed_at = Time.current
    end

    def call
      rows = []

      results.each do |host, result|
        rows.concat(
          if result.error
            [ unreachable_row(host, result.error) ]
          else
            container_rows(host, result.stdout)
          end
        )
      end

      Observation.insert_all!(rows) if rows.any?
      rows.size
    end

    private
      attr_reader :managed_app, :observed_at

      def results
        SshSession.new(managed_app).capture_many(managed_app.app_hosts) { docker_ps_command }
      end

      def docker_ps_command
        filters = [ "label=service=#{Shellwords.escape(managed_app.service)}" ]

        if managed_app.destination.present?
          filters << "label=destination=#{Shellwords.escape(managed_app.destination)}"
        end

        [
          "docker ps --all",
          *filters.map { |f| "--filter #{f}" },
          "--format #{Shellwords.escape(DOCKER_FORMAT_TEMPLATE)}"
        ].join(" ")
      end

      def container_rows(host, stdout)
        stdout = stdout.to_s.scrub # one host's odd bytes must not lose the whole round
        lines = stdout.lines.map(&:strip).reject(&:blank?)

        return [ empty_row(host) ] if lines.empty?
        if lines.none? { |line| line.start_with?("{") } && (problem = docker_problem(stdout))
          return [ unreachable_row(host, self.class.docker_problem_error(problem, stdout)) ]
        end

        rows = lines.filter_map { |line| container_row(host, line) }

        return [ unparseable_row(host, lines.size) ] if rows.empty?

        rows
      end

      # stderr is merged into stdout, so the reason docker gave is in the output.
      def docker_problem(stdout)
        key = FailureDiagnosis.call(stdout)&.fetch("key")
        key if DOCKER_PROBLEMS.include?(key)
      end

      def container_row(host, line)
        data = JSON.parse(line)
        name = data["name"].to_s
        role = data["role"].presence
        destination = data["destination"].presence

        base_row(host).merge(
          role: role,
          container_name: name,
          version: extract_version(name, role, destination),
          docker_status: data["state"],
          health: extract_health(data["status"])
        )
      rescue JSON::ParserError => e
        Rails.logger.error(
          "[Collectors::ContainerCollector] managed_app_id=#{managed_app.id} host=#{host} " \
          "无法解析 docker ps 输出的一行（#{e.class}，长度 #{line.to_s.bytesize} 字节），已跳过该行"
        )
        nil
      end

      def extract_version(name, role, destination)
        prefix = [ managed_app.service, role, destination ].compact.join("-")
        return nil unless name.start_with?("#{prefix}-")

        name.delete_prefix("#{prefix}-")
      end

      def extract_health(status)
        status.to_s[/\((healthy|unhealthy|health: starting)\)/, 1]
      end

      # Every row carries every column: insert_all! wants the same keys in each, and one unreachable
      # host must not lose the round for the others.
      def base_row(host)
        { managed_app_id: managed_app.id, host: host, reachable: true, error: nil,
          role: nil, container_name: nil, version: nil, docker_status: nil, health: nil,
          observed_at: observed_at, created_at: observed_at }
      end

      def empty_row(host)
        base_row(host)
      end

      def unreachable_row(host, error)
        base_row(host).merge(reachable: false, error: error.truncate(255))
      end

      def unparseable_row(host, line_count)
        base_row(host).merge(reachable: false,
                             error: self.class.unparseable_output_error(line_count))
      end
  end
end

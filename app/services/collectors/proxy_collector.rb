require "json"

module Collectors
  class ProxyCollector
    # Kamal registers a target by container ID ("791f079fc67b:80"), the panel knows containers by name,
    # so the running containers come along, marked, to translate one into the other.
    CONTAINER_MARKER = "panel-container=".freeze
    COMMAND = "docker ps --format '#{CONTAINER_MARKER}{{.ID}} {{.Names}}' 2>/dev/null; " \
              "docker exec kamal-proxy kamal-proxy list --json".freeze

    def self.call(managed_app)
      new(managed_app).call
    end

    # From the container's image, like Kamal's own check: kamal-proxy before v0.10 has no version command.
    IMAGE_MARKER = "panel-proxy-image=".freeze
    IMAGE_COMMAND = "docker inspect kamal-proxy --format '#{IMAGE_MARKER}{{.Config.Image}}' 2>/dev/null".freeze

    def initialize(managed_app)
      @managed_app = managed_app
      @observed_at = Time.current
    end

    def call
      rows = results.flat_map do |host, result|
        version = take_proxy_version!(result)
        rows_for(host, result).each { |row| row[:proxy_version] = version }
      end

      ProxyTarget.insert_all!(rows) if rows.any?
      rows.size
    end

    private
      attr_reader :managed_app, :observed_at

      # Hosts with status.proxy: false (config/collection.yml) are skipped: no `docker exec`, no row,
      # and ManagedAppStatus stops trusting what was read there before.
      def results
        hosts = managed_app.app_hosts.select { |host| CollectionSettings.current.for_host(host).proxy }
        return {} if hosts.empty?

        SshSession.new(managed_app).capture_many(hosts) { "#{IMAGE_COMMAND}; #{COMMAND}" }
      end

      def rows_for(host, result)
        return [ unreachable_row(host, result.error) ] if result.error

        names, stdout = split_container_names(result.stdout)
        return [ empty_row(host) ] if stdout.blank?

        parsed = safe_parse(json_payload(stdout))

        return [ unrecognized_row(host, stdout) ] unless recognized_shape?(parsed)

        entries = entries_for(parsed).select { |entry| belongs_to_this_app?(entry) }

        return [ empty_row(host) ] if entries.empty?

        entries.map { |entry| row(host, entry, names) }
      end

      # { "791f079fc67b" => "blog-web-production-abc1234" } and the output without those lines.
      def split_container_names(stdout)
        marked, rest = stdout.to_s.lines.partition { |line| line.start_with?(CONTAINER_MARKER) }
        pairs = marked.map { |line| line.delete_prefix(CONTAINER_MARKER).split }
        [ pairs.select { |pair| pair.size == 2 }.to_h, rest.join ]
      end

      # kamal-proxy occasionally writes a line to stderr on the happy path (already merged into
      # stdout).
      def json_payload(stdout)
        text = stdout.to_s
        start = text.index("{") || text.index("[")
        start ? text[start..] : text
      end

      def safe_parse(stdout)
        JSON.parse(stdout)
      rescue JSON::ParserError
        nil
      end

      # The top-level shape must be a Hash or an Array to count as "recognized";
      def recognized_shape?(parsed)
        parsed.is_a?(Hash) || parsed.is_a?(Array)
      end

      def entries_for(parsed)
        case parsed
        when Hash  then parsed.map { |name, value| { name: name, value: value } }
        when Array then parsed.map { |value| { name: nil, value: value } }
        end
      end

      # Reads the version off the image line and removes that line, so the rest is the proxy's answer
      # alone. "basecamp/kamal-proxy:v0.10.5" -> "v0.10.5"; nil for a tag that isn't a version.
      def take_proxy_version!(result)
        marked, rest = result.stdout.to_s.lines.partition { |line| line.start_with?(IMAGE_MARKER) }
        result.stdout = rest.join unless result.stdout.nil?
        marked.first.to_s.strip[/:(v?\d+(?:\.\d+)+[\w.-]*)(?:@|\z)/, 1]
      end

      def belongs_to_this_app?(entry)
        name = service_name_of(entry).to_s
        return false if name.blank?

        container_prefixes.include?(name)
      end

      def container_prefixes
        managed_app.parsed_config.roles.map { |role| role[:container_prefix] }
      end

      def service_name_of(entry)
        return entry[:name] if entry[:name].present?

        value = entry[:value]
        return nil unless value.is_a?(Hash)

        value["service"] || value["Service"] || value["name"] || value["Name"]
      end

      def target_of(entry)
        value = entry[:value]
        return nil unless value.is_a?(Hash)

        value["targets"] || value["Targets"] || value["target"] || value["Target"] ||
          value["hosts"] || value["Hosts"]
      end

      def state_of(entry)
        value = entry[:value]
        return nil unless value.is_a?(Hash)

        value["state"] || value["State"]
      end

      # A target that isn't a known ID (registered by name, or its container is gone) stays as it is.
      def named_targets(entry, names)
        Array(target_of(entry)).map do |target|
          container, port = target.to_s.split(":", 2)
          [ names.fetch(container, container), port ].compact.join(":")
        end
      end

      def row(host, entry, names)
        base_row(host).merge(
          service_name: service_name_of(entry),
          target: named_targets(entry, names).join(", ").presence,
          state: state_of(entry),
          raw: raw_json(entry)
        )
      end

      def raw_json(entry)
        entry[:name] ? JSON.generate({ entry[:name] => entry[:value] }) : JSON.generate(entry[:value])
      end

      # Every row carries every column: insert_all! wants the same keys in each.
      def base_row(host)
        { managed_app_id: managed_app.id, host: host, reachable: true, error: nil,
          service_name: nil, target: nil, state: nil, raw: nil,
          observed_at: observed_at, created_at: observed_at }
      end

      def empty_row(host)
        base_row(host)
      end

      def unreachable_row(host, error)
        base_row(host).merge(reachable: false, error: error.truncate(255))
      end

      def unrecognized_row(host, stdout)
        base_row(host).merge(raw: stdout.to_s.truncate(10_000))
      end
  end
end

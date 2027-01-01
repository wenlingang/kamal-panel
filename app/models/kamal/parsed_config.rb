# A value object under the Kamal namespace.
# The parse result is computed fresh every time (spec 5.1).
class Kamal::ParsedConfig
  attr_reader :minimum_proxy_version, :service, :destination, :roles, :app_hosts, :primary_host,
              :registry_server, :registry_password_env, :registry_username, :ssh_options,
              :image, :repository, :accessories, :aliases, :secret_names,
              :unbound_accessory_ports

  def initialize(attributes)
    @service               = attributes.fetch("service")
    @destination           = attributes["destination"]
    @roles                 = attributes.fetch("roles").map(&:symbolize_keys)
    @app_hosts             = attributes.fetch("app_hosts")
    @primary_host          = attributes["primary_host"]
    @minimum_proxy_version = attributes["minimum_proxy_version"]
    @registry_server       = attributes["registry_server"]
    @registry_password_env = attributes["registry_password_env"]
    # Literal usernames only (nil for a secret reference); read by RegistryProbe.
    @registry_username     = attributes["registry_username"]
    @ssh_options           = attributes.fetch("ssh_options").symbolize_keys
    # "org/app": the repository path inside the registry, without the server.
    @image                 = attributes["image"]
    # "registry.example.com/org/app": registry server + image, what `docker pull` takes.
    @repository            = attributes["repository"]
    # [{ name:, hosts:, image:, container_name: }]
    @accessories           = Array(attributes["accessories"]).map(&:symbolize_keys)
    # [{ name:, command:, shadowed: }], the raw aliases: section (see #alias_refusal).
    @aliases               = Array(attributes["aliases"]).map(&:symbolize_keys)
    @secret_names          = Array(attributes["secret_names"])
    # [{ accessory:, port:, key: }], published ports without a bind address. Kamal 2.13+ refuses to
    # run any command on such a config, though the panel can still read it.
    @unbound_accessory_ports = Array(attributes["unbound_accessory_ports"]).map(&:symbolize_keys)
  end

  def role_names
    roles.map { |role| role[:name] }
  end

  def container_prefix_for(role_name)
    roles.detect { |role| role[:name] == role_name.to_s }&.fetch(:container_prefix)
  end

  def accessory_names
    accessories.map { |accessory| accessory[:name] }
  end

  def accessory(name)
    accessories.detect { |accessory| accessory[:name] == name.to_s }
  end

  # The proxy settings of one role ({ hosts:, ssl:, path_prefixes: }), nil when it runs without
  # kamal-proxy.
  def proxy_for(role)
    proxy = role[:proxy]
    return nil unless proxy.is_a?(Hash)

    { hosts: Array(proxy["hosts"]), ssl: proxy["ssl"] == true, path_prefixes: Array(proxy["path_prefixes"]) }
  end

  # The hosts of the roles that run behind kamal-proxy.
  def proxy_hosts
    roles.select { |role| proxy_for(role) }.flat_map { |role| role[:hosts] }.uniq
  end

  # The domains kamal-proxy routes to this app, from proxy.hosts / proxy.host of every role:
  # [{ host: "app.example.com", ssl: true, roles: ["web"] }], in config order.
  def domains
    roles.each_with_object({}) do |role, by_host|
      proxy = proxy_for(role) or next

      proxy[:hosts].each do |host|
        entry = by_host[host] ||= { host: host, ssl: false, roles: [] }
        entry[:ssl] ||= proxy[:ssl]
        entry[:roles] << role[:name]
      end
    end.values
  end

  # Every host Kamal's commands without --hosts touch: app roles plus accessories (KAMAL.hosts).
  def all_hosts
    (app_hosts + accessories.flat_map { |accessory| Array(accessory[:hosts]) }).uniq
  end

  # Options an alias may not carry: -i needs a terminal the panel doesn't have, and -c/-d would make
  # Kamal read a different config than the one the panel shows and checks. Short options are checked
  # by every letter Thor could read as a flag (-pi, -i=true, -i1 all mean -i); long ones after
  # Thor's own normalisation (--config_file is --config-file, --interactive=true is --interactive).
  ALIAS_FORBIDDEN_SHORT = /[icd]/i
  ALIAS_FORBIDDEN_LONG = %w[ --interactive --config-file --destination ].freeze
  # Options whose value is the next word, for finding the accessory name after `accessory exec`.
  ALIAS_VALUED_OPTIONS = %w[ -e --env -h --hosts -r --roles ].freeze

  def alias_entry(name)
    aliases.detect { |entry| entry[:name] == name.to_s }
  end

  # Why the panel won't run this alias, or nil when it will. Only one-off commands run: `app exec`
  # or `accessory exec`, without a terminal, against this app's own config. Anything else an alias
  # can expand to (deploy, remove, server exec, proxy reboot) already has its own guarded button or
  # reaches past the app, so it stays on the command line.
  def alias_refusal(name)
    entry = alias_entry(name) or return :unknown
    return :shadowed if entry[:shadowed]

    words = alias_words(entry)
    return :not_exec unless words && %w[ app accessory ].include?(words[0]) && words[1] == "exec"
    # After "--" Thor stops reading options, so the --version/--config-file/--destination the panel
    # appends would land in the container's command instead and Kamal would read the default config.
    return :interactive_or_retarget if words.include?("--") || words.any? { |word| forbidden_alias_option?(word) }
    return :unknown_accessory if words[0] == "accessory" && !accessory_names.include?(alias_accessory(words))

    nil
  end

  def runnable_alias_names
    aliases.map { |entry| entry[:name] }.select { |name| alias_refusal(name).nil? }
  end

  # The hosts an alias runs on: the accessory's hosts for `accessory exec`, otherwise the primary
  # host under -p/--primary and every app host without it. -r/-h only narrow this further, so the
  # list may overstate but never understate.
  def alias_hosts(name)
    words = alias_words(alias_entry(name)) || []
    if words[0] == "accessory"
      Array(accessory(alias_accessory(words))&.dig(:hosts))
    elsif primary_only?(words)
      [ primary_host ].compact
    else
      app_hosts
    end
  end

  private
    def forbidden_alias_option?(word)
      if word.start_with?("--")
        ALIAS_FORBIDDEN_LONG.include?(word.split("=", 2).first.tr("_", "-"))
      elsif word.start_with?("-")
        word[1..].to_s[/\A[a-zA-Z]+/].to_s.match?(ALIAS_FORBIDDEN_SHORT)
      else
        false
      end
    end

    # -p alone means the global primary host; with -r/-h Kamal picks the primary among those
    # instead, so fall back to every app host (overstating, never understating).
    def primary_only?(words)
      short = words.select { |word| word.match?(/\A-(?!-)/) }.map { |word| word[1..].to_s[/\A[a-zA-Z]+/].to_s }
      primary = words.include?("--primary") || short.any? { |letters| letters.include?("p") }
      # -p false / -p=false / --primary=false turn it back off: run everywhere.
      return false if words.any? { |word| word == "false" || word.end_with?("=false") }
      narrowed = words.any? { |word| word.split("=", 2).first.match?(/\A--(?:roles|hosts)\z/) } ||
                 short.any? { |letters| letters.match?(/[rh]/) }
      primary && !narrowed
    end

    # The first plain word after `accessory exec`, skipping options and the values of those that
    # take one (`accessory exec --reuse db "psql"` names db).
    def alias_accessory(words)
      rest = words.drop(2)
      while (word = rest.shift)
        next rest.shift if ALIAS_VALUED_OPTIONS.include?(word)
        next if word.start_with?("-")

        return word
      end
    end

    def alias_words(entry)
      Shellwords.split(entry[:command].to_s) if entry
    rescue ArgumentError
      nil
    end
end

# A value object under the Kamal namespace.
# The parse result is computed fresh every time (spec 5.1).
class Kamal::ParsedConfig
  attr_reader :service, :destination, :roles, :app_hosts, :primary_host,
              :registry_server, :registry_password_env, :registry_username, :ssh_options,
              :image, :repository, :accessories, :aliases

  def initialize(attributes)
    @service               = attributes.fetch("service")
    @destination           = attributes["destination"]
    @roles                 = attributes.fetch("roles").map(&:symbolize_keys)
    @app_hosts             = attributes.fetch("app_hosts")
    @primary_host          = attributes["primary_host"]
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
  # Kamal read a different config than the one the panel shows and checks.
  ALIAS_FORBIDDEN_OPTIONS = /\A(?:-[a-zA-Z]*[icd][a-zA-Z]*|--(?:interactive|config-file|destination)(?:=.*)?)\z/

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
    return :unknown_accessory if words[0] == "accessory" && !accessory_names.include?(words[2])
    return :interactive_or_retarget if words.any? { |word| word.match?(ALIAS_FORBIDDEN_OPTIONS) }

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
      Array(accessory(words[2])&.dig(:hosts))
    elsif words.any? { |word| word == "--primary" || word.match?(/\A-[a-zA-Z]*p[a-zA-Z]*\z/) }
      [ primary_host ].compact
    else
      app_hosts
    end
  end

  private
    def alias_words(entry)
      Shellwords.split(entry[:command].to_s) if entry
    rescue ArgumentError
      nil
    end
end

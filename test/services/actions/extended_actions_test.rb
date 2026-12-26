require "test_helper"

# The actions added for "operations up front" (spec §5): exact argv, lock/confirm flags, and the
# target check against the app's own parsed config.
class Actions::ExtendedActionsTest < ActiveSupport::TestCase
  def build_app(fixture = "accessory_deploy.yml")
    ManagedApp.new(name: "blog", config_yaml: file_fixture(fixture).read, destination: "production")
  end

  def action(name, **options) = Actions::Base.find(name).new(build_app, **options)

  test "restart refuses a host outside the app's hosts, including accessory-only hosts" do
    assert_raises(Actions::Base::InvalidTarget) { action("restart", target: "10.0.0.9").validate_target! }
    assert_raises(Actions::Base::InvalidTarget) { action("restart", target: "10.0.0.3").validate_target! }
  end

  test "restart on one host passes it to --hosts as Kamal's fnmatch will match it" do
    yaml = file_fixture("accessory_deploy.yml").read
    app = ManagedApp.new(name: "blog", destination: "production",
                         config_yaml: yaml.sub("- 10.0.0.1", "- deploy@10.0.0.1").sub("- 10.0.0.2", "- \"[2001:db8::5]\""))
    hosts = app.parsed_config.app_hosts
    assert_includes hosts, "deploy@10.0.0.1"
    assert_includes hosts, "[2001:db8::5]"

    restart = ->(target) { Actions::Base.find("restart").new(app, target:, target_version: "abc123") }

    assert_equal [ "--hosts", "deploy@10.0.0.1" ], restart.("deploy@10.0.0.1").cli_args.last(2)
    filter = restart.("[2001:db8::5]").cli_args.last
    assert_equal "\\[2001:db8::5\\]", filter
    assert File.fnmatch(filter, "[2001:db8::5]", File::FNM_EXTGLOB)
    assert_equal [ "[2001:db8::5]" ], restart.("[2001:db8::5]").affected_hosts
  end

  # proxy_restart restarts the same old container; only a reboot replaces it with the version the
  # current Kamal requires. --confirmed answers Kamal's own prompt (the panel has no terminal), and
  # --version keeps the lock from falling back to git.
  test "proxy_reboot reboots kamal-proxy host by host without Kamal's prompt" do
    reboot = action("proxy_reboot")
    args = reboot.cli_args

    assert_equal [ "proxy", "reboot", "--rolling", "--confirmed", "--version" ], args.first(5)
    assert_match(/\Apanel-\h{8}\z/, args.last)
    assert Actions::ProxyReboot.confirm_by_name?
    assert Actions::ProxyReboot.changes_host?
    assert_equal build_app.cached_app_hosts, reboot.affected_hosts
    assert_raises(Actions::Base::InvalidTarget) { action("proxy_reboot", target: "10.0.0.1").validate_target! }
  end

  # bootstrap runs on KAMAL.hosts, so accessory-only hosts are affected too.
  test "server_bootstrap installs Docker on every host of the app, accessories included" do
    bootstrap = action("server_bootstrap", target_version: "abc123")

    assert_equal [ "server", "bootstrap", "--version", "abc123" ], bootstrap.cli_args
    assert Actions::ServerBootstrap.changes_host?
    assert_includes bootstrap.affected_hosts, "10.0.0.3"
    assert_equal build_app.parsed_config.all_hosts, bootstrap.affected_hosts
  end

  test "only the host-level maintenance actions change the hosts themselves" do
    assert_equal %w[ proxy_reboot server_bootstrap ],
                 Actions::Base.registry.select { |_name, klass| klass.changes_host? }.keys.sort
  end

  # The value lands in argv: no shell, but Thor would still read "--..." as an option.
  test "a target that looks like an option is rejected even before the config lookup" do
    assert_raises(Actions::Base::InvalidTarget) { action("accessory_restart", target: "--help").validate_target! }
  end
end

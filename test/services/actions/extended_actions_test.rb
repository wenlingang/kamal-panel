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

  # The value lands in argv: no shell, but Thor would still read "--..." as an option.
  test "a target that looks like an option is rejected even before the config lookup" do
    assert_raises(Actions::Base::InvalidTarget) { action("accessory_restart", target: "--help").validate_target! }
  end
end

require "test_helper"

# One-off commands come only from the aliases: section an admin wrote, and only the kinds the panel
# can run without a terminal against the config it shows.
class Actions::RunAliasTest < ActiveSupport::TestCase
  def build_app = ManagedApp.new(name: "blog", config_yaml: file_fixture("alias_deploy.yml").read, destination: "production")

  def config = @config ||= build_app.parsed_config

  def run_alias(target, version: "abc123") = Actions::RunAlias.new(build_app, target:, target_version: version)

  test "the parser hands over every alias with its raw command" do
    assert_equal %w[ migrate uname psql console other ship rem ghost dashdash eqi numi longcfg rolep accreuse pfalse ],
                 config.aliases.map { |a| a[:name] }
    assert_equal 'app exec --reuse "bin/rails db:migrate"', config.alias_entry("migrate")[:command]
  end

  test "only terminal-free app/accessory exec against this config can run" do
    assert_equal %w[ migrate uname psql rolep accreuse pfalse ], config.runnable_alias_names
    assert_equal :interactive_or_retarget, config.alias_refusal("console")
    assert_equal :interactive_or_retarget, config.alias_refusal("other")
    assert_equal :not_exec, config.alias_refusal("ship")
    assert_equal :unknown_accessory, config.alias_refusal("ghost")
    assert_equal :unknown, config.alias_refusal("nope")
  end

  # Thor reads -i=true and -i1 as -i, --config_file as --config-file, and stops reading options
  # after "--", which would push the panel's own --config-file/--version into the container command.
  test "option spellings Thor accepts don't slip past the refusal" do
    %w[ dashdash eqi numi longcfg ].each do |name|
      assert_equal :interactive_or_retarget, config.alias_refusal(name), name
    end
  end

  # Thor runs `kamal rem` as `kamal remove`: such a name would wipe the app instead of running the alias.
  test "a name that is a built-in Kamal command or a prefix of one is refused" do
    assert_equal :shadowed, config.alias_refusal("rem")
  end

  test "argv is the alias name and the running version, nothing the caller wrote" do
    assert_equal [ "migrate", "--version", "abc123" ], run_alias("migrate").cli_args
    assert_raises(Actions::Base::InvalidVersion) { run_alias("migrate", version: nil).validate! }
  end

  test "aliases the panel won't run, and options in disguise, are invalid targets" do
    %w[ console ship rem ghost nope --help ].each do |name|
      assert_raises(Actions::Base::InvalidTarget, name) { run_alias(name).validate_target! }
    end
    assert_nothing_raised { run_alias("psql").validate! }
  end

  test "affected hosts follow what the alias runs on" do
    assert_equal %w[ 10.0.0.1 10.0.0.2 ], run_alias("migrate").affected_hosts
    assert_equal [ config.primary_host ], run_alias("uname").affected_hosts
    assert_equal %w[ 10.0.0.3 ], run_alias("psql").affected_hosts
    assert_equal %w[ 10.0.0.3 ], run_alias("accreuse").affected_hosts
    # -p with -r: Kamal picks that role's primary, so every app host is listed rather than a wrong one.
    assert_equal %w[ 10.0.0.1 10.0.0.2 ], run_alias("rolep").affected_hosts
    assert_equal %w[ 10.0.0.1 10.0.0.2 ], run_alias("pfalse").affected_hosts
  end

  test "an app without aliases has none" do
    app = ManagedApp.new(name: "blog", config_yaml: file_fixture("accessory_deploy.yml").read, destination: "production")
    assert_empty app.parsed_config.aliases
    assert_empty app.parsed_config.runnable_alias_names
  end
end

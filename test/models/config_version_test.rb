require "test_helper"

class ConfigVersionTest < ActiveSupport::TestCase
  setup do
    @yaml = file_fixture("simple_deploy.yml").read
  end

  test "creating an app records the first version" do
    app = ManagedApp.create!(name: "blog", config_yaml: @yaml)
    assert_equal [ 1 ], app.config_versions.pluck(:number)
    assert_equal "initial", app.config_versions.first.source
  end

  test "an app without history gets the old state as a baseline on its first change" do
    app = ManagedApp.create!(name: "blog", config_yaml: @yaml)
    app.config_versions.delete_all # created before history existed

    app.update!(config_yaml: @yaml + "\n# changed\n")
    versions = app.config_versions.order(:number)
    assert_equal [ 1, 2 ], versions.map(&:number)
    assert_equal @yaml, versions.first.config_yaml
    assert_equal [ "config_yaml" ], versions.last.changed_fields
    assert_includes versions.last.comparison(versions.first).config_yaml_lines, "+# changed"
  end

  test "only config fields make a version, and secrets keep names and digests but never values" do
    app = ManagedApp.create!(name: "blog", config_yaml: @yaml, kamal_secrets: "A=one\nB=two\n")

    assert_no_difference -> { app.config_versions.count } do
      app.update!(name: "blog-renamed", version_format: "tag")
    end

    app.update!(kamal_secrets: "A=uno\nC=three\n")
    version = app.config_versions.recent_first.first
    assert_equal [ "kamal_secrets" ], version.changed_fields
    assert_equal({ added: [ "C" ], removed: [ "B" ], changed: [ "A" ] }, version.comparison(version.previous).secrets)
    stored = ConfigVersion.connection.select_value("SELECT secret_digests FROM config_versions WHERE id = #{version.id}")
    assert_no_match(/uno|three/, stored)
  end

  test "lines inside a quoted multi-line value are never taken for secret names" do
    pem = "KEY=\"-----BEGIN KEY-----\nMIIBabc==\nOTHER=part\n-----END KEY-----\"\nB='x\ny=z'\nC=plain\n"
    digests = ConfigVersion.secret_digests_for(pem)
    assert_equal %w[B C KEY], digests.keys.sort
    raw = ManagedApp.create!(name: "blog", config_yaml: @yaml, kamal_secrets: pem).config_versions.first
    stored = ConfigVersion.connection.select_value("SELECT secret_digests FROM config_versions WHERE id = #{raw.id}")
    assert_no_match(/KEY|MIIBabc/, stored) # digests are encrypted too
  end

  test "an unquoted key pasted by mistake does not leak its lines as names" do
    text = "KEY=-----BEGIN KEY-----\nAbC123==\nOTHER=part\n-----END KEY-----\nB=x\nPad==\n"
    assert_equal %w[B KEY], ConfigVersion.secret_digests_for(text).keys.sort
  end

  test "a blank field submitted as an empty string or CRLF line endings are not a change" do
    app = ManagedApp.create!(name: "blog", config_yaml: @yaml)
    assert_no_difference -> { app.config_versions.count } do
      app.update!(destination_config_yaml: "", config_yaml: @yaml.gsub("\n", "\r\n"))
    end
  end

  test "the first version's diff is all additions" do
    app = ManagedApp.create!(name: "blog", config_yaml: @yaml)
    lines = app.config_versions.first.comparison(nil).config_yaml_lines
    assert_equal [ "@@" ] + @yaml.lines(chomp: true).map { |line| "+#{line}" }, lines
  end

  test "hooks are stored encrypted" do
    app = ManagedApp.create!(name: "blog", config_yaml: @yaml)
    app.update!(kamal_hooks: { "pre-deploy" => "echo secret-token" }.to_json)
    version = app.config_versions.recent_first.first

    assert_equal [ "pre-deploy" ], version.comparison(version.previous).hooks[:added]
    raw = ConfigVersion.connection.select_value("SELECT kamal_hooks FROM config_versions WHERE id = #{version.id}")
    assert_no_match(/secret-token/, raw)
  end

  test "old versions beyond the limit are dropped" do
    app = ManagedApp.create!(name: "blog", config_yaml: @yaml)
    stub_const(ConfigVersion, :KEEP, 3) do
      4.times { |i| app.update!(config_yaml: @yaml + "\n# #{i}\n") }
    end
    assert_equal [ 3, 4, 5 ], app.config_versions.order(:number).pluck(:number)
  end

  private
    def stub_const(klass, name, value)
      old = klass.send(:remove_const, name)
      klass.const_set(name, value)
      yield
    ensure
      klass.send(:remove_const, name)
      klass.const_set(name, old)
    end
end

require "test_helper"

class ManagedAppTest < ActiveSupport::TestCase
  def valid_yaml
    file_fixture("simple_deploy.yml").read
  end

  test "rejects an unparseable deploy.yml and gives the reason" do
    app = ManagedApp.new(name: "broken", config_yaml: "不是配置")

    refute app.valid?
    assert_match(/无法解析/, app.errors[:config_yaml].join)
  end

  test "a new config may not publish an accessory port without a bind address, an old one stays editable" do
    skip "Kamal before 2.13 accepts these ports" if Gem.loaded_specs["kamal"].version < Gem::Version.new("2.13")

    unbound = YAML.load(valid_yaml).merge(
      "accessories" => { "db" => { "image" => "mysql:8", "host" => "127.0.0.1", "port" => "3306:3306" } }
    ).to_yaml
    app = ManagedApp.new(name: "blog", config_yaml: unbound, destination: "production")

    refute app.valid?
    assert_match(/accessory db.*3306:3306.*127\.0\.0\.1/, app.errors[:config_yaml].join)

    # Saved before the panel moved to Kamal 2.13.
    app.save!(validate: false)
    app = ManagedApp.find(app.id)
    assert app.update(name: "renamed"), app.errors.full_messages.join
    assert app.update(name: "renamed again", config_yaml: unbound.gsub("\n", "\r\n"), destination_config_yaml: ""),
           app.errors.full_messages.join
    assert_equal [ "127.0.0.1" ], app.app_hosts
    refute app.update(config_yaml: "#{unbound}# edited\n")
    assert app.update(config_yaml: unbound.sub("3306:3306", "127.0.0.1:3306:3306")), app.errors.full_messages.join
  end

  # --- destination ends up as part of a filename used to build a path, see the same-named
  # comment in Kamal::ConfigParser; here we only test ManagedApp's own responsibility:
  # block invalid destinations at the outermost layer and give a user-readable error,
  # instead of letting the request reach Kamal::ConfigParser and hit a filesystem
  # exception or worse. ------

  def destination_override_yaml
    <<~YAML
      servers:
        web:
          - 10.0.0.9
        worker:
          hosts:
            - 10.0.0.9
          cmd: bin/jobs
    YAML
  end

  # ---- Deactivation (branch app-deactivate) -----------------------------------
  #
  # Hard deletion is blocked by auditing: audit_logs has a foreign key pointing at
  # managed_apps, and audit rows are by design undeletable. This is the same shape as
  # "users only deactivate, never delete", and the answer is the same.

  def deactivatable_app
    ManagedApp.create!(
      name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production",
      ssh_credential: Credential.create!(kind: "ssh_key", value: FakeHost.private_key, name: "生产集群"),
      registry_credential: RegistryCredential.create!(name: "Docker Hub", value: "s3cr3t")
    )
  end

  # These two must live and die together: nulling without deactivating, the app keeps
  # being collected but has no key; deactivating without nulling, the credential still
  # can't be deleted -- and the original problem would have gone unsolved.
  test "deactivating stamps a timestamp and releases both credential bindings" do
    app = deactivatable_app

    app.deactivate!

    assert_predicate app, :deactivated?
    assert_nil app.ssh_credential
    assert_nil app.registry_credential
  end

  test "going public on the status page needs a public name, apps already public keep saving" do
    app = ManagedApp.create!(name: "blog-public", config_yaml: valid_yaml)

    assert_not app.update(public_status: true)
    assert app.errors[:public_name].any?
    assert app.update(public_status: true, public_name: "Blog")
    assert_not app.update(public_name: "")

    app.update_columns(public_name: nil)
    assert app.reload.update(name: "blog-renamed", public_name: "")
  end
end

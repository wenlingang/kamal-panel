require "test_helper"

class HostKeysControllerTest < ActionDispatch::IntegrationTest
  setup do
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read,
                                      destination: "production")
    @host = @managed_app.parsed_config.all_hosts.first
    @key = OpenSSL::PKey::RSA.new(2048).public_key
    SshHostKey.remember!(SshHostKey.host_alias(@host, @managed_app.parsed_config.ssh_options), @key)
    @developer = users(:three)
    @managed_app.members << @developer
  end

  test "the overview shows each host's fingerprint, and only admins get the reset button" do
    sign_in_as users(:two)
    get managed_app_path(@managed_app)
    assert_select ".host-keys td", text: /#{Regexp.escape(@key.fingerprint("sha256"))}/
    assert_select ".host-keys button", text: I18n.t("managed_apps.show.host_key_reset")

    sign_in_as @developer
    get managed_app_path(@managed_app)
    assert_select ".host-keys td", text: /#{Regexp.escape(@key.fingerprint("sha256"))}/
    assert_select ".host-keys button", 0
  end

  test "an admin resets a host key and it is audited" do
    sign_in_as users(:two)

    assert_difference -> { SshHostKey.count } => -1, -> { AuditLog.where(action_name: "host_key.reset").count } => 1 do
      delete managed_app_host_key_path(@managed_app, ssh_host: @host)
    end
    assert_redirected_to managed_app_path(@managed_app)
  end

  test "a member cannot reset a host key" do
    sign_in_as @developer

    assert_no_difference -> { SshHostKey.count } do
      delete managed_app_host_key_path(@managed_app, ssh_host: @host)
    end
  end

  test "hosts outside the app's config are refused" do
    SshHostKey.remember!("10.9.9.9", OpenSSL::PKey::RSA.new(2048).public_key)
    sign_in_as users(:two)

    assert_no_difference -> { SshHostKey.count } do
      delete managed_app_host_key_path(@managed_app, ssh_host: "10.9.9.9")
    end
  end
end

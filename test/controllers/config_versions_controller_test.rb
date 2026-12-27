require "test_helper"

class ConfigVersionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @yaml = file_fixture("simple_deploy.yml").read
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: @yaml,
                                      kamal_hooks: { "pre-deploy" => "echo v1" }.to_json)
    @managed_app.update!(config_yaml: @yaml + "\n# second\n", kamal_hooks: { "pre-deploy" => "echo v2" }.to_json)
    @developer = users(:three)
    @managed_app.members << @developer
  end

  test "the history tab lists versions and the version page shows the diff" do
    sign_in_as @developer
    get managed_app_path(@managed_app, tab: "history")
    assert_select "#config-history tbody tr", 2

    get managed_app_config_version_path(@managed_app, 2)
    assert_response :success
    assert_select "pre.diff .diff-add", text: "+# second"
    assert_select ".name-changes", text: /pre-deploy/
    assert_no_match(/echo v2/, response.body)
    # Members can look but not restore.
    get managed_app_config_version_path(@managed_app, 1)
    assert_select "form[action=?]", restore_managed_app_config_version_path(@managed_app, 1), 0
  end

  test "people who cannot open the edit page do not see the history" do
    sign_in_as users(:one)
    get managed_app_path(@managed_app, tab: "history")
    assert_select "#config-history", 0

    get managed_app_config_version_path(@managed_app, 1)
    assert_redirected_to root_path
  end

  test "an admin restores an earlier version, which is recorded and audited" do
    sign_in_as users(:two)

    assert_difference -> { AuditLog.where(action_name: "app.config_restore").count } => 1 do
      post restore_managed_app_config_version_path(@managed_app, 1)
    end
    assert_redirected_to managed_app_path(@managed_app, tab: "history", anchor: "config-history")

    @managed_app.reload
    assert_equal @yaml, @managed_app.config_yaml
    assert_equal({ "pre-deploy" => "echo v1" }, JSON.parse(@managed_app.kamal_hooks))
    latest = @managed_app.config_versions.recent_first.first
    assert_equal [ 3, "restore", 1 ], [ latest.number, latest.source, latest.restored_from_number ]
    assert_equal users(:two), latest.user
  end

  test "restoring the version already in place changes nothing" do
    sign_in_as users(:two)
    assert_no_difference -> { @managed_app.config_versions.count } do
      post restore_managed_app_config_version_path(@managed_app, 2)
    end
  end

  test "secrets are left alone by a restore" do
    @managed_app.update!(kamal_secrets: "TOKEN=abc\n")
    sign_in_as users(:two)
    post restore_managed_app_config_version_path(@managed_app, 1)
    assert_equal "TOKEN=abc\n", @managed_app.reload.kamal_secrets
  end

  test "a member cannot restore" do
    sign_in_as @developer
    assert_no_difference -> { @managed_app.config_versions.count } do
      post restore_managed_app_config_version_path(@managed_app, 1)
    end
    assert_equal @yaml + "\n# second\n", @managed_app.reload.config_yaml
  end

  test "editing the app through the form records who changed it" do
    sign_in_as users(:two)
    patch managed_app_path(@managed_app), params: { managed_app: { config_yaml: @yaml + "\n# third\n" } }
    latest = @managed_app.config_versions.recent_first.first
    assert_equal [ "edit", users(:two), [ "config_yaml" ] ], [ latest.source, latest.user, latest.changed_fields ]
  end
end

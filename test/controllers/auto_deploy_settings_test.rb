require "test_helper"

class AutoDeploySettingsTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:two)
    @developer = users(:three)
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production")
    @app.members << @developer
  end

  test "only an admin turns auto deploy on, and the deploys run as that admin" do
    sign_in_as @developer
    patch managed_app_path(@app), params: { managed_app: { name: "blog", auto_deploy_enabled: "1" } }
    assert_not @app.reload.auto_deploy_enabled?

    sign_out
    sign_in_as @admin
    patch managed_app_path(@app), params: { managed_app: { name: "blog", auto_deploy_enabled: "1" } }
    @app.reload
    assert @app.auto_deploy_enabled?
    assert_equal @admin, @app.auto_deploy_by

    get edit_managed_app_path(@app)
    assert_response :success
    assert_match I18n.t("guardrails.form.auto_deploy_by", name: @admin.display_name), response.body
  end
end

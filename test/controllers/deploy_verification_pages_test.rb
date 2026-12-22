require "test_helper"

class DeployVerificationPagesTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as(users(:two)) # admin
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production")
    @app.deploy_events.create!(version: "good001", source: "panel", succeeded_at: 2.hours.ago, created_at: 2.hours.ago)
    @app.deploy_events.create!(version: "bad0002", source: "panel", succeeded_at: 20.minutes.ago,
                               verification: "suspicious", verified_at: 5.minutes.ago,
                               verification_notes: [ { "key" => "unhealthy", "args" => { "host" => "127.0.0.1" } } ])
  end

  test "a suspicious latest deploy gets a callout leading to the rollback form with the previous version" do
    get managed_app_path(@app)

    assert_response :success
    assert_select ".deploy-verification-callout", text: /bad0002/
    assert_select ".deploy-verification-callout a[href=?]",
                  managed_app_path(@app, tab: "actions", rollback: "good001", anchor: "action-group-rollback")
  end

  test "deploy history shows the verdict with its reasons" do
    get managed_app_path(@app, tab: "history")

    assert_response :success
    assert_select ".deploy-verification .status-badge", text: /#{I18n.t("deploy_verification.states.suspicious")}/
    assert_select ".verification-reasons li", text: /127\.0\.0\.1/
  end

  test "the rollback form comes back with the suggested version picked" do
    at = 1.minute.ago.change(usec: 0)
    Observation.create!(managed_app: @app, host: "127.0.0.1", role: "web", reachable: true, version: "good001",
                        docker_status: "exited", container_name: "blog-web-production-good001", observed_at: at)
    Observation.create!(managed_app: @app, host: "127.0.0.1", role: "web", reachable: true, version: "bad0002",
                        docker_status: "running", container_name: "blog-web-production-bad0002", observed_at: at)

    get managed_app_lock_path(@app, rollback: "good001")

    assert_select "input[type=radio][name=version][value=good001][checked]"
  end
end

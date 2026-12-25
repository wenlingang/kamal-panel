require "test_helper"

# Release guardrails in the panel: freezes and the pause after rollback refuse deploys (never
# rollback), and a protected app's deploy waits for a second person.
class DeployGuardrailsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read,
                                      destination: "production")
    @admin = users(:two)
    @developer = users(:three)
    @managed_app.members << @developer
  end

  def deploy_tab = managed_app_path(@managed_app, tab: "deploy")

  def assert_refused(&block)
    assert_no_difference -> { AuditLog.count } do
      assert_no_enqueued_jobs(only: RunActionJob, &block)
    end
  end

  test "a freeze refuses panel deploys before anything is audited, but not rollback" do
    DeployFreeze.create!(managed_app: @managed_app, starts_at: 1.minute.ago, reason: "release week")
    sign_in_as @admin

    assert_refused { post managed_app_deploy_path(@managed_app), params: { version: "abc123" } }
    assert_redirected_to deploy_tab
    assert_match "release week", flash[:alert]

    assert_refused { post managed_app_actions_path(@managed_app), params: { name: "deploy", version: "abc123" } }

    assert_enqueued_with(job: RunActionJob) do
      post managed_app_actions_path(@managed_app), params: { name: "rollback", version: "abc123", confirm_name: "blog" }
    end

    get deploy_tab
    assert_select ".deploy-freeze-banner", text: /release week/
  end

  test "a freeze refuses restarting onto a version that isn't running, not a plain restart" do
    Observation.create!(managed_app: @managed_app, host: "127.0.0.1", role: "web",
                        container_name: "blog-web-production-v1", version: "v1",
                        docker_status: "running", reachable: true, observed_at: Time.current)
    DeployFreeze.create!(managed_app: @managed_app, starts_at: 1.minute.ago, reason: "release week")
    sign_in_as @admin

    assert_refused { post managed_app_actions_path(@managed_app), params: { name: "restart", version: "v2" } }
    assert_match "release week", flash[:alert]

    assert_enqueued_with(job: RunActionJob) do
      post managed_app_actions_path(@managed_app), params: { name: "restart", version: "v1" }
    end
  end

  test "a freeze refuses booting a version only a stopped container or one drifted host carries" do
    app = ManagedApp.create!(name: "shop", config_yaml: file_fixture("two_host_deploy.yml").read)
    observe = lambda do |host, version, status|
      Observation.create!(managed_app: app, host: host, role: "web", container_name: "blog-web-#{version}",
                          version: version, docker_status: status, reachable: true, observed_at: Time.current)
    end
    observe.("10.0.0.1", "v2", "running")
    observe.("10.0.0.2", "v1", "exited")
    DeployFreeze.create!(managed_app: app, starts_at: 1.minute.ago, reason: "release week")
    sign_in_as @admin

    # v1 is only on a stopped container: booting it everywhere would take 10.0.0.1 back to v1.
    assert_refused { post managed_app_actions_path(app), params: { name: "restart", version: "v1" } }
    assert_match "release week", flash[:alert]

    # Drift: 10.0.0.2 runs v1 too, so neither version is the one a plain restart keeps.
    Observation.where(managed_app: app, host: "10.0.0.2").delete_all
    observe.("10.0.0.2", "v1", "running")
    assert_refused { post managed_app_actions_path(app), params: { name: "restart", version: "v1" } }
    assert_refused { post managed_app_actions_path(app), params: { name: "restart", version: "v2" } }
  end

  test "a freeze refuses restarting by stale data, which may predate a deploy made outside the panel" do
    Observation.create!(managed_app: @managed_app, host: "127.0.0.1", role: "web",
                        container_name: "blog-web-production-v1", version: "v1",
                        docker_status: "running", reachable: true, observed_at: 2.days.ago)
    DeployFreeze.create!(managed_app: @managed_app, starts_at: 1.minute.ago, reason: "release week")
    sign_in_as @admin

    assert_refused { post managed_app_actions_path(@managed_app), params: { name: "restart", version: "v1" } }
    assert_match "release week", flash[:alert]
  end

  test "a protected app sends restarting onto another version to the deploy tab" do
    @managed_app.update!(require_deploy_approval: true)
    Observation.create!(managed_app: @managed_app, host: "127.0.0.1", role: "web",
                        container_name: "blog-web-production-v1", version: "v1",
                        docker_status: "exited", reachable: true, observed_at: Time.current)
    sign_in_as @admin

    assert_refused { post managed_app_actions_path(@managed_app), params: { name: "restart", version: "v1" } }
  end

  test "a deploy queued before a freeze started is refused when it comes to run" do
    log = AuditLog.start!(user: @admin, managed_app: @managed_app, action_name: "deploy",
                          target_version: "v2", hosts: [ "127.0.0.1" ])
    DeployFreeze.create!(managed_app: @managed_app, starts_at: 1.minute.ago, reason: "release week")

    RunActionJob.new.perform(log.id)

    log.reload
    assert_equal "failure", log.result
    assert_match "release week", log.output_digest
  end

  test "a global freeze covers every app" do
    DeployFreeze.create!(starts_at: 1.minute.ago)
    sign_in_as @admin

    assert_refused { post managed_app_deploy_path(@managed_app), params: { version: "abc123" } }
  end

  test "paused after rollback: deploy refused, banner with resume, resuming is audited" do
    @managed_app.pause_deploys!(user: @admin, reason: "rolled back to v1")
    sign_in_as @developer

    assert_refused { post managed_app_deploy_path(@managed_app), params: { version: "abc123" } }
    assert_match "rolled back to v1", flash[:alert]

    get deploy_tab
    assert_select ".deploy-pause-banner form[action=?]", managed_app_deploy_pause_path(@managed_app)

    delete managed_app_deploy_pause_path(@managed_app)
    assert_not @managed_app.reload.deploys_paused?
    assert_equal "deploy_pause.resume", AuditLog.last.action_name

    assert_enqueued_with(job: RunActionJob) do
      post managed_app_deploy_path(@managed_app), params: { version: "abc123" }
    end
  end

  test "ops can't resume deploys" do
    @managed_app.pause_deploys!(user: @admin, reason: "x")
    sign_in_as users(:one)

    delete managed_app_deploy_pause_path(@managed_app)
    assert @managed_app.reload.deploys_paused?
  end

  test "only admin manages freezes; ending one keeps the row" do
    sign_in_as @developer
    get deploy_freezes_path
    assert_redirected_to root_path
    post deploy_freezes_path, params: { deploy_freeze: { managed_app_id: "", duration: "60" } }
    assert_empty DeployFreeze.all

    sign_out
    sign_in_as @admin
    get new_deploy_freeze_path
    assert_response :success
    post deploy_freezes_path, params: { deploy_freeze: { managed_app_id: @managed_app.id, duration: "60", reason: "audit",
                                                         starts_at: 1.minute.ago.strftime("%Y-%m-%dT%H:%M") } }
    freeze = DeployFreeze.sole
    assert_redirected_to deploy_freezes_path
    assert DeployFreeze.active_for(@managed_app)

    get deploy_freezes_path
    assert_select "td", text: "audit"

    delete deploy_freeze_path(freeze)
    assert_nil DeployFreeze.active_for(@managed_app)
    assert_equal %w[deploy_freeze.create deploy_freeze.end], AuditLog.order(:id).last(2).map(&:action_name)
  end

  test "a protected app's deploy waits for someone else, who approves it into a normal run" do
    @managed_app.update!(require_deploy_approval: true)
    sign_in_as @developer

    assert_no_enqueued_jobs(only: RunActionJob) do
      post managed_app_deploy_path(@managed_app), params: { version: "abc123" }
    end
    approval = DeployApproval.sole
    assert_redirected_to deploy_tab
    assert_equal [ "pending", @developer, "abc123" ], [ approval.status, approval.user, approval.target_version ]
    assert_equal "deploy_approval.request", AuditLog.last.action_name

    # The requester can't approve their own request.
    assert_refused { post approve_managed_app_deploy_approval_path(@managed_app, approval) }
    assert approval.reload.pending?

    # The panel's other deploy path doesn't get around it either.
    assert_refused { post managed_app_actions_path(@managed_app), params: { name: "deploy", version: "abc123" } }

    sign_out
    sign_in_as @admin
    get deploy_tab
    assert_select ".deploy-approvals form[action=?]", approve_managed_app_deploy_approval_path(@managed_app, approval)

    assert_enqueued_with(job: RunActionJob) do
      post approve_managed_app_deploy_approval_path(@managed_app, approval)
    end
    approval.reload
    assert_equal [ "approved", @admin ], [ approval.status, approval.decided_by ]
    log = approval.audit_log
    assert_equal [ "deploy", "abc123", "pending", @developer ], [ log.action_name, log.target_version, log.result, log.user ]
    assert_redirected_to managed_app_action_path(@managed_app, log)

    # Already decided: approving twice runs nothing.
    assert_refused { post approve_managed_app_deploy_approval_path(@managed_app, approval) }
  end

  test "freezes apply again at approval time, and a request can be rejected" do
    @managed_app.update!(require_deploy_approval: true)
    approval = @managed_app.deploy_approvals.create!(user: @developer, target_version: "abc123",
                                                     config_digest: @managed_app.deploy_config_digest)
    DeployFreeze.create!(starts_at: 1.minute.ago, reason: "holiday")
    sign_in_as @admin

    assert_refused { post approve_managed_app_deploy_approval_path(@managed_app, approval) }
    assert_match "holiday", flash[:alert]
    assert approval.reload.pending?

    post reject_managed_app_deploy_approval_path(@managed_app, approval)
    assert_equal [ "rejected", @admin ], [ approval.reload.status, approval.decided_by ]
    assert_equal "deploy_approval.reject", AuditLog.last.action_name
  end

  test "only admin turns on approval in the app form" do
    sign_in_as @developer
    patch managed_app_path(@managed_app), params: { managed_app: { require_deploy_approval: "1" } }
    assert_not @managed_app.reload.require_deploy_approval?

    sign_out
    sign_in_as @admin
    patch managed_app_path(@managed_app), params: { managed_app: { require_deploy_approval: "1" } }
    assert @managed_app.reload.require_deploy_approval?
  end

  test "a config, hooks or secrets change after the request refuses the approval" do
    @managed_app.update!(require_deploy_approval: true)
    sign_in_as @developer
    post managed_app_deploy_path(@managed_app), params: { version: "abc123" }
    approval = DeployApproval.sole

    @managed_app.update!(kamal_secrets: "DB_PASSWORD=changed")
    sign_out
    sign_in_as @admin

    assert_refused { post approve_managed_app_deploy_approval_path(@managed_app, approval) }
    assert_match I18n.t("flash.deploy_approval.config_changed"), flash[:alert]
    assert approval.reload.pending?

    # Pointing the app at another repository or file is a change too.
    @managed_app.update!(kamal_secrets: nil)
    approval.update!(config_digest: @managed_app.deploy_config_digest)
    @managed_app.update!(repository: "evil/blog")
    assert_refused { post approve_managed_app_deploy_approval_path(@managed_app, approval) }
  end
end

require "test_helper"

class AutoDeployTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  SHA = "a" * 40

  class FakeClient
    attr_accessor :sha, :ci

    def initialize(sha:, ci:)
      @sha = sha
      @ci = ci
    end

    def default_branch = "main"

    def commits(branch: nil, limit: 30)
      raise "auto deploy must only follow the default branch, got #{branch.inspect}" unless branch == "main"

      [ GitProviders::Commit.new(sha:, title: "t", message: "t", author_name: "a", author_avatar: nil,
                                 committed_at: Time.current, web_url: nil) ].first(limit)
    end

    def ci_status(_sha) = ci
  end

  setup do
    Rails.cache.clear
    @admin = users(:two)
    @connection = GitConnection.create!(name: "gh", provider: "github", token: "t")
    Current.session = @admin.sessions.create!
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production",
                              git_connection: @connection, repository: "acme/blog", auto_deploy_enabled: true)
    Current.reset
    @client = FakeClient.new(sha: SHA, ci: "success")
    @image = :present
  end

  def run_check
    app = ManagedApp.find(@app.id)
    client = @client
    image = @image
    app.define_singleton_method(:git_client) { client }
    service = AutoDeploy.new(app)
    service.define_singleton_method(:image_status) { |_version| image }
    service.call
  end

  def running!(version)
    Observation.create!(managed_app: @app, host: "127.0.0.1", role: "web", container_name: "blog-web-production-#{version}",
                        version:, docker_status: "running", reachable: true, observed_at: Time.current)
  end

  test "turning it on records the admin it runs as" do
    assert_equal @admin, @app.auto_deploy_by
    @app.update!(auto_deploy_enabled: false)
    assert_nil @app.reload.auto_deploy_by
  end

  test "deploys the newest commit once CI passed and the image is pushed, and only once" do
    assert_enqueued_with(job: RunActionJob) { assert_equal :deployed, run_check }
    log = AuditLog.where(action_name: "deploy").sole
    assert_equal [ @admin, SHA, "pending" ], [ log.user, log.target_version, log.result ]
    assert AuditLog.exists?(action_name: "auto_deploy.deploy", detail: SHA)
    assert_equal SHA, @app.reload.auto_deploy_version

    # The run is still pending: no second deploy, and once it's over the version counts as handled.
    log.update_columns(result: "failure")
    assert_no_enqueued_jobs(only: RunActionJob) { assert_equal :done, run_check }
    assert_equal 1, AuditLog.where(action_name: "deploy").count
  end

  test "a deploy the run refused (lock held) is tried again after a while" do
    assert_equal :deployed, run_check
    log = AuditLog.where(action_name: "deploy").sole
    log.update_columns(result: "failure", command: RunActionJob::NOT_RUN, finished_at: 1.minute.ago)
    assert_equal :done, run_check

    # A run that failed after Kamal may have started is not a refusal.
    log.update_columns(command: "(执行出错)", finished_at: 10.minutes.ago)
    assert_equal :done, run_check

    log.update_columns(command: RunActionJob::NOT_RUN)
    assert_equal :deployed, run_check
    assert_equal 2, AuditLog.where(action_name: "deploy").count
  end

  test "a version deployed by hand before its CI finished is not deployed again later" do
    @client.ci = "pending"
    running!(SHA)
    assert_equal :already_live, run_check
    Observation.where(managed_app: @app).delete_all
    running!("old")
    @client.ci = "success"
    assert_no_enqueued_jobs(only: RunActionJob) { assert_equal :done, run_check }
  end

  test "waits for CI and the image, and leaves a failed CI alone" do
    @client.ci = "pending"
    assert_equal :waiting_ci, run_check
    @client.ci = "failure"
    assert_equal :ci_failed, run_check
    @client.ci = "none"
    assert_equal :ci_unavailable, run_check
    @client.ci = "success"
    @image = :unknown
    assert_equal :waiting_image, run_check
    assert_nil @app.reload.auto_deploy_version
    assert_equal "waiting_image", @app.auto_deploy_status
    assert_not AuditLog.exists?(action_name: "deploy")
  end

  test "a version already running is marked handled without deploying" do
    running!(SHA)
    assert_no_enqueued_jobs(only: RunActionJob) { assert_equal :already_live, run_check }
    assert_equal SHA, @app.reload.auto_deploy_version
  end

  test "a freeze or a pause blocks it, and it deploys once lifted" do
    @app.pause_deploys!(user: @admin, reason: "rolled back")
    assert_no_enqueued_jobs(only: RunActionJob) { assert_equal :blocked, run_check }
    assert_nil @app.reload.auto_deploy_version

    @app.resume_deploys!
    assert_equal :deployed, run_check
  end

  test "waits while another action is queued or running" do
    AuditLog.start!(user: @admin, managed_app: @app, action_name: "restart", target_version: "old", hosts: [])
    assert_equal :busy, run_check
    assert_nil @app.reload.auto_deploy_version
  end

  test "a protected app gets a waiting request instead, which anyone who may deploy can approve" do
    @app.update_columns(require_deploy_approval: true)
    assert_no_enqueued_jobs(only: RunActionJob) { assert_equal :approval_requested, run_check }
    approval = DeployApproval.sole
    assert_equal [ "pending", SHA, @admin, true ], [ approval.status, approval.target_version, approval.user, approval.auto_deploy ]
    assert approval.approvable_by?(@admin)

    # A newer commit replaces the waiting request.
    @client.sha = "b" * 40
    assert_equal :approval_requested, run_check
    assert_equal [ "rejected", "pending" ], DeployApproval.order(:id).pluck(:status)

    pending = DeployApproval.pending.sole
    @app.update_columns(auto_deploy_enabled: false)
    assert_not pending.approvable_by?(users(:one))

    @app.update_columns(auto_deploy_enabled: true)
    Current.session = @admin.sessions.create!
    @app.update!(auto_deploy_enabled: false)
    @app.update!(auto_deploy_enabled: true)
    Current.reset
    assert_not DeployApproval.pending.exists?
  end

  test "stops when the admin it runs as is no longer one" do
    @admin.update_columns(role: "ops")
    assert_equal :actor_unavailable, run_check
    assert_not AuditLog.exists?(action_name: "deploy")
  end

  test "follows the default branch even when a member points the app at another branch" do
    @app.update_columns(git_branch: "feature/x")
    assert_equal :deployed, run_check
  end

  test "tag-versioned apps aren't supported" do
    @app.update_columns(version_format: "tag")
    assert_equal :unsupported_format, run_check
  end

  test "apps without it on are skipped" do
    @app.update_columns(auto_deploy_enabled: false)
    assert_nil run_check
  end
end

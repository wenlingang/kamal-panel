require "test_helper"

# MCP phase two: request_deploy / request_restart only create a pending DeployApproval; a person
# signed in to the panel confirms it, and only then does anything run.
class McpActionRequestsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    Rails.cache.clear
    InstanceSetting.current.update!(mcp_enabled: true)
    @admin = users(:two)
    @ops = users(:one)
    @developer = users(:three)
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read,
                              destination: "production", mcp_actions_allowed: true)
    @app.members << @developer
    @dev_token_record, @dev_token = ApiToken.issue!(user: @developer, name: "laptop")
  end

  def call_tool(name, arguments = {}, token: @dev_token)
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }.to_json,
                 headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{token}" }
    JSON.parse(response.body)["result"]
  end

  def deploy_tab = managed_app_path(@app, tab: "deploy")

  def running!(version, docker_status: "running", at: Time.current)
    Observation.create!(managed_app: @app, host: "127.0.0.1", role: "web", container_name: "blog-web-production-#{version}",
                        version:, docker_status:, reachable: true, observed_at: at)
  end

  test "request_deploy creates a pending request and runs nothing until the requester confirms it in the panel" do
    result = nil
    assert_no_enqueued_jobs(only: RunActionJob) do
      result = call_tool("request_deploy", { app: "blog", version: "abc123" })
    end
    assert_not result["isError"], result.inspect
    payload = result["structuredContent"]
    approval = DeployApproval.sole
    assert_equal [ "pending", "deploy", "abc123", @developer, @dev_token_record ],
                 [ approval.status, approval.action_name, approval.target_version, approval.user, approval.api_token ]
    assert_equal [ approval.id, "pending" ], [ payload["request_id"], payload["status"] ]
    assert_includes payload["confirm_url"], deploy_tab
    assert_equal [ "deploy_approval.mcp_request", "deploy abc123" ], [ AuditLog.last.action_name, AuditLog.last.detail ]

    # One waiting request per app.
    again = call_tool("request_deploy", { app: "blog", version: "def456" })
    assert again["isError"]
    assert_equal 1, DeployApproval.count

    sign_in_as @developer
    get deploy_tab
    assert_select ".deploy-approvals form[action=?]", approve_managed_app_deploy_approval_path(@app, approval)

    assert_enqueued_with(job: RunActionJob) do
      post approve_managed_app_deploy_approval_path(@app, approval)
    end
    approval.reload
    assert_equal [ "approved", @developer ], [ approval.status, approval.decided_by ]
    log = approval.audit_log
    assert_equal [ "deploy", "abc123", @developer ], [ log.action_name, log.target_version, log.user ]

    status = call_tool("get_action_request", { id: approval.id })["structuredContent"]
    assert_equal [ "approved", log.id ], [ status["status"], status["audit_log_id"] ]
  end

  test "an app not opened to MCP, a user who may not deploy it and a freeze are refused" do
    @app.update!(mcp_actions_allowed: false)
    assert call_tool("request_deploy", { app: "blog", version: "abc123" })["isError"]
    assert call_tool("request_restart", { app: "blog", version: "abc123" })["isError"]

    @app.update!(mcp_actions_allowed: true)
    _, ops_token = ApiToken.issue!(user: @ops, name: "ops")
    result = call_tool("request_deploy", { app: "blog", version: "abc123" }, token: ops_token)
    assert_equal "App not found: blog", result["content"].first["text"]

    DeployFreeze.create!(managed_app: @app, reason: "launch", user: @admin, starts_at: 1.minute.ago)
    assert call_tool("request_deploy", { app: "blog", version: "abc123" })["isError"]
    assert_equal 0, DeployApproval.count
  end

  test "request_restart only restarts a running version and runs as a restart once confirmed" do
    running!("abc1234")
    assert call_tool("request_restart", { app: "blog", version: "other99" })["isError"]

    result = call_tool("request_restart", { app: "blog" })
    assert_not result["isError"], result.inspect
    approval = DeployApproval.sole
    assert_equal [ "restart", "abc1234" ], [ approval.action_name, approval.target_version ]

    sign_in_as @developer
    assert_enqueued_with(job: RunActionJob) do
      post approve_managed_app_deploy_approval_path(@app, approval)
    end
    log = approval.reload.audit_log
    assert_equal [ "restart", "abc1234", @developer ], [ log.action_name, log.target_version, log.user ]
  end

  test "a restart whose version stopped running is refused at confirmation" do
    running!("abc1234")
    call_tool("request_restart", { app: "blog" })
    running!("zzz9999", at: 1.second.from_now)

    sign_in_as @developer
    assert_no_enqueued_jobs(only: RunActionJob) do
      post approve_managed_app_deploy_approval_path(@app, DeployApproval.sole)
    end
    assert DeployApproval.sole.pending?
  end

  test "a stopped app can't be restarted onto its old version" do
    running!("abc1234", docker_status: "exited")
    result = call_tool("request_restart", { app: "blog", version: "abc1234" })
    assert result["isError"]
    assert_equal 0, DeployApproval.count
  end

  test "a protected app still needs someone other than the requester" do
    @app.update!(require_deploy_approval: true)
    call_tool("request_deploy", { app: "blog", version: "abc123" })
    approval = DeployApproval.sole

    sign_in_as @developer
    assert_no_enqueued_jobs(only: RunActionJob) do
      post approve_managed_app_deploy_approval_path(@app, approval)
    end
    assert approval.reload.pending?

    sign_out
    sign_in_as @admin
    assert_enqueued_with(job: RunActionJob) do
      post approve_managed_app_deploy_approval_path(@app, approval)
    end
    assert_equal [ "approved", @admin ], [ approval.reload.status, approval.decided_by ]
  end

  test "revoking the token or closing the app to MCP takes the request back" do
    call_tool("request_deploy", { app: "blog", version: "abc123" })
    approval = DeployApproval.sole
    sign_in_as @admin

    @dev_token_record.revoke!
    assert_no_enqueued_jobs(only: RunActionJob) { post approve_managed_app_deploy_approval_path(@app, approval) }
    assert approval.reload.pending?

    @dev_token_record.update!(revoked_at: nil)
    @app.update!(mcp_actions_allowed: false)
    assert_no_enqueued_jobs(only: RunActionJob) { post approve_managed_app_deploy_approval_path(@app, approval) }
    assert approval.reload.pending?

    get deploy_tab
    assert_select ".deploy-approvals form[action=?]", approve_managed_app_deploy_approval_path(@app, approval), count: 0
    post reject_managed_app_deploy_approval_path(@app, approval)
    assert_equal "rejected", approval.reload.status
  end

  test "only an admin opens an app to MCP requests" do
    sign_in_as @developer
    @app.update!(mcp_actions_allowed: false)
    patch managed_app_path(@app), params: { managed_app: { name: "blog", mcp_actions_allowed: "1" } }
    assert_not @app.reload.mcp_actions_allowed?

    sign_out
    sign_in_as @admin
    patch managed_app_path(@app), params: { managed_app: { name: "blog", mcp_actions_allowed: "1" } }
    assert @app.reload.mcp_actions_allowed?
  end

  test "a requester who lost the right to deploy the app takes the request back" do
    call_tool("request_deploy", { app: "blog", version: "abc123" })
    @app.members.delete(@developer)
    sign_in_as @admin
    assert_no_enqueued_jobs(only: RunActionJob) { post approve_managed_app_deploy_approval_path(@app, DeployApproval.sole) }
    assert DeployApproval.sole.pending?
  end

  test "a request taking the waiting slot while another is being confirmed closes the old one if it can't run" do
    call_tool("request_deploy", { app: "blog", version: "abc123" })
    first = DeployApproval.sole
    sign_in_as @developer

    # Config adoption refuses after the claim; meanwhile a new MCP request took the waiting slot.
    RepoConfigAdoption.singleton_class.alias_method(:original_call, :call)
    RepoConfigAdoption.define_singleton_method(:call) do |app, *, **|
      app.deploy_approvals.create!(user: first.user, api_token: first.api_token, target_version: "def456",
                                   config_digest: app.deploy_config_digest)
      "refused"
    end
    assert_no_enqueued_jobs(only: RunActionJob) { post approve_managed_app_deploy_approval_path(@app, first) }
    assert_redirected_to deploy_tab
    assert_equal "rejected", first.reload.status
    assert_equal [ "def456" ], DeployApproval.pending.pluck(:target_version)
  ensure
    RepoConfigAdoption.singleton_class.alias_method(:call, :original_call)
    RepoConfigAdoption.singleton_class.send(:remove_method, :original_call)
  end

  test "get_action_request hides requests of apps the user may not deploy" do
    call_tool("request_deploy", { app: "blog", version: "abc123" })
    _, ops_token = ApiToken.issue!(user: @ops, name: "ops")
    result = call_tool("get_action_request", { id: DeployApproval.sole.id }, token: ops_token)
    assert_equal "Request not found", result["content"].first["text"]
  end
end

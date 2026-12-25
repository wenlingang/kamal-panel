require "test_helper"

class Api::McpControllerTest < ActionDispatch::IntegrationTest
  SECRET = "SENTINEL-c0ffee-SECRET".freeze

  setup do
    Rails.cache.clear
    InstanceSetting.current.update!(mcp_enabled: true)
    @admin = users(:two)
    @ops = users(:one)
    @developer = users(:three)
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read + "\n# #{SECRET}\n",
                              destination: "production")
    @app.update_columns(kamal_secrets: SECRET, kamal_hooks: { "pre-deploy" => SECRET }.to_json)
    _, @token = ApiToken.issue!(user: @admin, name: "laptop")
  end

  def rpc(method, params = {}, token: @token, id: 1, headers: {})
    body = { jsonrpc: "2.0", method:, params: }
    body[:id] = id unless id.nil?
    post "/mcp", params: body.to_json,
         headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{token}" }.merge(headers)
    response.body.present? ? JSON.parse(response.body) : nil
  end

  def call_tool(name, arguments = {}, token: @token)
    rpc("tools/call", { name:, arguments: }, token:)["result"]
  end

  test "is a 404 for everyone while MCP is off" do
    InstanceSetting.current.update!(mcp_enabled: false)
    rpc("ping")
    assert_response :not_found
  end

  test "rejects a missing, unknown, revoked or expired token and a deactivated user" do
    rpc("ping", token: "")
    assert_response :unauthorized
    rpc("ping", token: "kpm_nope")
    assert_response :unauthorized

    revoked, revoked_plain = ApiToken.issue!(user: @admin, name: "old")
    revoked.revoke!
    rpc("ping", token: revoked_plain)
    assert_response :unauthorized

    expired, expired_plain = ApiToken.issue!(user: @admin, name: "expired")
    expired.update!(expires_at: 1.minute.ago)
    rpc("ping", token: expired_plain)
    assert_response :unauthorized

    _, ops_plain = ApiToken.issue!(user: @ops, name: "ops")
    @ops.deactivate!
    rpc("ping", token: ops_plain)
    assert_response :unauthorized
    @ops.reactivate!
    rpc("ping", token: ops_plain)
    assert_response :unauthorized
  end

  test "stores only a digest and records last use" do
    token = ApiToken.last
    assert_not_includes ApiToken.pluck(:token_digest), @token
    assert @token.start_with?("kpm_")

    rpc("ping")
    assert_response :success
    assert_not_nil token.reload.last_used_at
  end

  test "rejects a foreign Origin" do
    rpc("ping", headers: { "Origin" => "https://evil.example" })
    assert_response :forbidden
  end

  test "GET has no stream" do
    get "/mcp", headers: { "Authorization" => "Bearer #{@token}" }
    assert_response :method_not_allowed
  end

  test "initialize negotiates the protocol version" do
    result = rpc("initialize", { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "t", version: "1" } })["result"]
    assert_equal "2025-03-26", result["protocolVersion"]
    assert result["capabilities"].key?("tools")

    result = rpc("initialize", { protocolVersion: "1999-01-01" })["result"]
    assert_equal Mcp::Server::PROTOCOL_VERSIONS.first, result["protocolVersion"]
  end

  test "a notification gets 202 and no body; unknown methods and bad JSON get JSON-RPC errors" do
    rpc("notifications/initialized", id: nil)
    assert_response :accepted

    assert_equal(-32601, rpc("resources/list")["error"]["code"])
    assert_equal(-32602, rpc("tools/call", { name: "deploy" })["error"]["code"])

    post "/mcp", params: "{nope", headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{@token}" }
    assert_response :bad_request
    assert_equal(-32700, JSON.parse(response.body)["error"]["code"])
  end

  test "lists the read-only tools and the two request tools" do
    tools = rpc("tools/list")["result"]["tools"]
    assert_equal %w[list_apps get_app_status list_deploys get_action_run search_logs list_alerts get_host_metrics
                    list_attention_items request_deploy request_restart get_action_request], tools.map { |tool| tool["name"] }
    writing = tools.reject { |tool| tool.dig("annotations", "readOnlyHint") }.map { |tool| tool["name"] }
    assert_equal %w[request_deploy request_restart], writing
  end

  test "list_apps and get_app_status describe the app" do
    Observation.create!(managed_app: @app, host: "127.0.0.1", role: "web", container_name: "blog-web-production-abc1234",
                        version: "abc1234", docker_status: "running", reachable: true, observed_at: Time.current)

    apps = call_tool("list_apps")["structuredContent"]["apps"]
    assert_equal [ "blog" ], apps.map { |app| app["name"] }
    assert_equal [ "blog.example.com" ], apps.first["domains"]

    status = call_tool("get_app_status", { app: "blog" })["structuredContent"]
    assert_equal %w[web worker], status["roles"]
    assert_equal "abc1234", status["hosts"].find { |row| row["role"] == "web" }["version"]
  end

  test "an unknown app and an app one may not read look the same" do
    missing = call_tool("search_logs", { app: "nope" })
    _, dev_plain = ApiToken.issue!(user: @developer, name: "dev")
    forbidden = call_tool("search_logs", { app: "blog" }, token: dev_plain)

    assert missing["isError"]
    assert forbidden["isError"]
    assert_match "App not found", forbidden["content"].first["text"]
  end

  test "get_action_run follows the action's own permission" do
    log = AuditLog.start!(user: @admin, managed_app: @app, action_name: "deploy", target_version: "abc1234", hosts: [ "127.0.0.1" ])
    log.finish!(result: "failure", command: "kamal deploy", output_digest: "boom", duration_ms: 10)

    assert_equal "boom", call_tool("get_action_run", { id: log.id })["structuredContent"]["output"]

    _, ops_plain = ApiToken.issue!(user: @ops, name: "ops")
    assert call_tool("get_action_run", { id: log.id }, token: ops_plain)["isError"]
  end

  test "a broken config is reported without its error text" do
    @app.update_columns(last_poll_error: "could not parse: #{SECRET}", first_poll_error_at: Time.current)

    status = call_tool("get_app_status", { app: "blog" })["structuredContent"]
    assert_equal "config_unparseable", status.dig("config", "error")
  end

  test "no tool ever returns the app's config, secrets, hooks or error text" do
    @app.update_columns(last_poll_error: "bad #{SECRET}", first_poll_error_at: Time.current)
    log = AuditLog.start!(user: @admin, managed_app: @app, action_name: "deploy", target_version: "abc1234", hosts: [])
    log.finish!(result: "success", command: "kamal deploy", output_digest: "ok", duration_ms: 1)
    HostMetric.create!(managed_app: @app, host: "127.0.0.1", sampled_at: Time.current, load1: 0.5,
                       mem_total_bytes: 100, mem_available_bytes: 50)
    channel = NotificationChannel.create!(name: "hook", kind: "webhook", target: "https://hooks.example.com/#{SECRET}")
    rule = AlertRule.create!(name: "broken", condition: "unhealthy", for_minutes: 0, notification_channels: [ channel ])
    AlertEvent.create!(alert_rule: rule, managed_app: @app, state: "firing", message_key: "config_broken",
                       message_args: { "error" => "line 3: #{SECRET}" }, started_at: Time.current)

    Mcp::Tools::ALL.each do |tool|
      body = rpc("tools/call", { name: tool.tool_name, arguments: { app: "blog", id: log.id } }).to_json
      assert_not_includes body, SECRET, "#{tool.tool_name} leaked a secret"
    end
    assert_equal 1, call_tool("list_alerts")["structuredContent"]["alerts"].size
  end

  test "get_host_metrics takes each host's newest sample" do
    HostMetric.create!(managed_app: @app, host: "10.0.0.1", sampled_at: 1.minute.ago, load1: 1.0)
    HostMetric.create!(managed_app: @app, host: "10.0.0.2", sampled_at: 4.minutes.ago, load1: 2.0)
    HostMetric.create!(managed_app: @app, host: "10.0.0.2", sampled_at: 9.minutes.ago, load1: 9.0)
    HostMetric.create!(managed_app: @app, host: "10.0.0.3", sampled_at: 2.hours.ago, load1: 3.0)

    hosts = call_tool("get_host_metrics", { app: "blog" })["structuredContent"]["hosts"]
    assert_equal [ [ "10.0.0.1", 1.0 ], [ "10.0.0.2", 2.0 ] ], hosts.map { |row| [ row["host"], row["load1"] ] }
  end

  test "an unexpected exception becomes a fixed message" do
    ManagedAppStatus.define_singleton_method(:new) { |*| raise "#{SECRET} exploded" }
    result = call_tool("get_app_status", { app: "blog" })
    assert result["isError"]
    assert_equal "Internal error", result["content"].first["text"]
  ensure
    ManagedAppStatus.singleton_class.send(:remove_method, :new)
  end
end

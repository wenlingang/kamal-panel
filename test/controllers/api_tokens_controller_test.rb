require "test_helper"

class ApiTokensControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:two)
    @ops = users(:one)
  end

  test "creating shows the token once and audits it" do
    sign_in_as @ops
    post api_tokens_path, params: { name: "laptop", days: 30 }
    follow_redirect!

    token = @ops.api_tokens.last
    plain = flash[:api_token]
    assert plain.start_with?("kpm_")
    assert_includes response.body, plain
    assert_equal token, ApiToken.usable(plain)
    assert_in_delta 30.days.from_now, token.expires_at, 5
    assert AuditLog.exists?(action_name: "api_token.create", user: @ops)

    get api_tokens_path
    assert_not_includes response.body, plain
  end

  test "a member can't revoke someone else's token, an admin can" do
    token, = ApiToken.issue!(user: @admin, name: "admin-laptop")
    sign_in_as @ops
    delete api_token_path(token)
    assert_not token.reload.revoked?

    other, = ApiToken.issue!(user: @ops, name: "ops-laptop")
    sign_out
    sign_in_as @admin
    get api_tokens_path
    assert_includes response.body, "ops-laptop"
    delete api_token_path(other)
    assert other.reload.revoked?
    assert AuditLog.exists?(action_name: "api_token.revoke", target_user: @ops)
  end

  test "only an admin switches MCP, and it is audited" do
    sign_in_as @ops
    patch mcp_setting_path, params: { enabled: true }
    assert_not InstanceSetting.mcp_enabled?

    sign_out
    sign_in_as @admin
    patch mcp_setting_path, params: { enabled: true }
    assert InstanceSetting.mcp_enabled?
    assert AuditLog.exists?(action_name: "mcp.enable")
  end

  test "changing one's password revokes one's tokens" do
    token, = ApiToken.issue!(user: @ops, name: "laptop")
    sign_in_as @ops
    patch account_password_path, params: { current_password: "password", password: "new-password-1",
                                           password_confirmation: "new-password-1" }
    assert token.reload.revoked?
  end
end

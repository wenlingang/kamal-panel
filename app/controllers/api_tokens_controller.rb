# Personal API tokens for MCP (account → API tokens). Everyone manages their own; an admin also
# sees everyone's and can revoke them, and switches MCP on or off for the whole panel
# (McpSettingsController). Tokens are never shown again after creation and never deleted: a revoked
# one stays listed so the audit trail and "last used" keep their meaning.
class ApiTokensController < ApplicationController
  def index
    @setting = InstanceSetting.current
    @tokens = Current.user.api_tokens.order(created_at: :desc)
    @all_tokens = ApiToken.includes(:user).where.not(user: Current.user).order(created_at: :desc) if Current.user.admin?
  end

  def create
    token, plain = ApiToken.issue!(user: Current.user, name: params[:name].to_s.strip, days: params[:days])
    AuditLog.record_access!(user: Current.user, action_name: "api_token.create", detail: token.name)
    redirect_to api_tokens_path, flash: { api_token: plain }
  rescue ActiveRecord::RecordInvalid
    redirect_to api_tokens_path, alert: t(".invalid")
  end

  def destroy
    token = ApiToken.find(params[:id])
    # One's own, or an admin revoking anyone's.
    return redirect_to(api_tokens_path, alert: t("flash.no_permission")) unless token.user == Current.user || Current.user.admin?

    unless token.revoked?
      token.revoke!
      AuditLog.record_access!(user: Current.user, action_name: "api_token.revoke", target_user: token.user,
                              detail: token.name)
    end
    redirect_to api_tokens_path, notice: t(".revoked", name: token.name)
  end
end

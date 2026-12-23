# The panel-wide MCP switch (off by default). Admin only; audited.
class McpSettingsController < ApplicationController
  def update
    return redirect_to(api_tokens_path, alert: t("flash.no_permission")) unless Current.user.admin?

    enabled = ActiveModel::Type::Boolean.new.cast(params[:enabled]) || false
    setting = InstanceSetting.current
    if setting.mcp_enabled? != enabled
      setting.update!(mcp_enabled: enabled)
      AuditLog.record_access!(user: Current.user, action_name: enabled ? "mcp.enable" : "mcp.disable")
    end
    redirect_to api_tokens_path, notice: t(enabled ? ".enabled" : ".disabled")
  end
end

# A deploy or restart waiting for a person, in one of two ways:
#
# - A panel deploy of a protected app (ManagedApp#require_deploy_approval), waiting for a second
#   person. The requester can't approve their own request but may withdraw it by rejecting.
# - A request made through MCP (api_token set) for an app an admin opened to it
#   (ManagedApp#mcp_actions_allowed). Nothing an MCP client does runs anything: a person signed in to
#   the panel confirms it. The token's own user may confirm it there, unless the app also needs a
#   second person, which still applies.
# - A deploy AutoDeploy found ready for a protected app (auto_deploy set, requested as the admin who
#   turned auto deploy on). Nobody asked for it, so anyone who may deploy approves it, the admin too.
#
# Approving runs it through the usual path (AuditLog.start!, RunActionJob).
class DeployApproval < ApplicationRecord
  STATUSES = %w[pending approved rejected].freeze
  ACTIONS = %w[deploy restart].freeze

  belongs_to :managed_app
  # The requester.
  belongs_to :user
  belongs_to :decided_by, class_name: "User", optional: true
  belongs_to :audit_log, optional: true
  # Set when the request came through MCP.
  belongs_to :api_token, optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :action_name, inclusion: { in: ACTIONS }
  validates :target_version, presence: true

  scope :pending, -> { where(status: "pending") }

  def pending? = status == "pending"
  def via_mcp? = api_token_id.present?
  def restart? = action_name == "restart"

  def approvable_by?(approver)
    return false unless pending?
    # Turning MCP off (for the panel or the app), revoking the token or the requester losing the
    # right to deploy the app takes back what it asked for.
    return false if via_mcp? && !mcp_request_live?
    return managed_app.auto_deploy_enabled? if auto_deploy?
    return true if approver.id != user_id

    via_mcp? && !managed_app.require_deploy_approval?
  end

  def mcp_request_live?
    InstanceSetting.mcp_enabled? && managed_app.mcp_actions_allowed? && api_token&.usable? &&
      ManagedAppPolicy.new(user, managed_app).act?
  end

  # What the request is bound to: a deploy may take deploy.yml from the repository at the version,
  # so its source is bound (ManagedApp#deploy_config_digest); a restart runs on the stored config.
  def current_config_digest
    restart? ? managed_app.run_config_digest : managed_app.deploy_config_digest
  end
end

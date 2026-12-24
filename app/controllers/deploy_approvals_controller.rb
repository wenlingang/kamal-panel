# Approving or rejecting a protected app's pending deploy (DeployApproval). Both need act? on the
# app; approving also needs someone other than the requester, and the freeze / pause checks run
# again, since time has passed since the request.
class DeployApprovalsController < ApplicationController
  before_action :set_approval

  def approve
    return redirect_to(deploy_tab, alert: t("flash.deploy_approval.not_approvable")) unless @approval.approvable_by?(Current.user)
    if (reason = @managed_app.deploy_block_reason)
      return redirect_to deploy_tab, alert: reason
    end
    # What was asked for is what gets approved: a config, hooks or secrets change since the request
    # needs a new one.
    unless @approval.config_digest == @managed_app.deploy_config_digest
      return redirect_to deploy_tab, alert: t("flash.deploy_approval.config_changed")
    end

    Actions::Deploy.new(@managed_app, target_version: @approval.target_version).validate!

    # Claimed with a conditional update so two approvers pressing at once run it only once.
    now = Time.current
    claimed = DeployApproval.where(id: @approval.id, status: "pending")
                            .update_all(status: "approved", decided_by_id: Current.user.id, decided_at: now, updated_at: now)
    return redirect_to(deploy_tab, alert: t("flash.deploy_approval.not_approvable")) if claimed.zero?

    begin
      if (alert = RepoConfigAdoption.call(@managed_app, @approval.target_version, user: Current.user,
                                                                                   requester: @approval.user))
        release_claim
        return redirect_to deploy_tab, alert:
      end
      # Built after the config may have changed: the hosts come from the config being deployed.
      action = Actions::Deploy.new(@managed_app, target_version: @approval.target_version)

      # The deploy is the requester's; the approval row says who let it through.
      log = AuditLog.start!(user: @approval.user, managed_app: @managed_app, action_name: "deploy",
                            target_version: action.target_version, hosts: action.affected_hosts,
                          config_digest: @managed_app.run_config_digest)
    rescue StandardError
      # Anything failing between the claim and the queued run puts the request back, rather than
      # leaving it approved with nothing behind it.
      release_claim
      raise
    end
    @approval.update_columns(audit_log_id: log.id)
    AuditLog.record_access!(user: Current.user, action_name: "deploy_approval.approve", managed_app: @managed_app,
                            detail: @approval.target_version)
    RunActionJob.perform_later(log.id)

    redirect_to managed_app_action_path(@managed_app, log)
  rescue Actions::Base::InvalidVersion
    redirect_to deploy_tab, alert: t("flash.invalid_version")
  rescue Kamal::ConfigParser::ParseError
    redirect_to deploy_tab, alert: t("flash.config_unparseable")
  end

  # The requester may reject too: that withdraws the request.
  def reject
    # Conditional, like approving: a reject racing an approval must not relabel a deploy already queued.
    now = Time.current
    rejected = DeployApproval.where(id: @approval.id, status: "pending")
                             .update_all(status: "rejected", decided_by_id: Current.user.id, decided_at: now, updated_at: now)
    return redirect_to(deploy_tab, alert: t("flash.deploy_approval.not_approvable")) if rejected.zero?

    AuditLog.record_access!(user: Current.user, action_name: "deploy_approval.reject", managed_app: @managed_app,
                            detail: @approval.target_version)
    redirect_to deploy_tab, notice: t("flash.deploy_approval.rejected")
  end

  private
    def set_approval
      @managed_app = ManagedApp.find(params[:managed_app_id])
      require_permission!(:act, @managed_app)
      return if performed?

      @approval = @managed_app.deploy_approvals.find(params[:id])
    end

    def deploy_tab = managed_app_path(@managed_app, tab: "deploy")

    def release_claim
      @approval.update_columns(status: "pending", decided_by_id: nil, decided_at: nil)
    end
end

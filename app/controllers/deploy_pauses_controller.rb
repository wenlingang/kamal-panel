# "Resume deploys" after a rollback paused them (RunActionJob#pause_after_rollback). Anyone who may
# deploy the app may resume; the resume is audited.
class DeployPausesController < ApplicationController
  def destroy
    managed_app = ManagedApp.find(params[:managed_app_id])
    require_permission!(:act, managed_app)
    return if performed?

    if managed_app.deploys_paused?
      reason = managed_app.deploys_paused_reason
      managed_app.resume_deploys!
      AuditLog.record_access!(user: Current.user, action_name: "deploy_pause.resume", managed_app:, detail: reason)
    end
    redirect_to managed_app_path(managed_app, tab: "deploy"), notice: t("flash.deploy_pause.resumed")
  end
end

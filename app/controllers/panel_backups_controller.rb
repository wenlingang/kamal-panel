# The panel's own database copies: "Back up now", and downloading one through a link signed for a
# few minutes (the file goes straight from the bucket to the browser). A copy holds every user,
# audit and (encrypted) secret: admin only, and every run and download is audited.
class PanelBackupsController < ApplicationController
  authorize :manage, on: BackupDestination, only: %i[ create download ]

  DOWNLOAD_LINK_TTL = 5.minutes

  def create
    return redirect_to(backup_destinations_path, alert: t(".not_enabled")) unless InstanceSetting.current.panel_backup_enabled?
    # The job would drop a second copy while one runs (limits_concurrency); say so instead of "started".
    return redirect_to(backup_destinations_path, alert: t(".already_running")) if PanelBackup.where(state: "running").exists?

    PanelBackupJob.perform_later(Current.user)
    AuditLog.record_access!(user: Current.user, action_name: "panel_backup.run")
    redirect_to backup_destinations_path, notice: t(".started")
  end

  def download
    backup = PanelBackup.find(params[:id])
    return redirect_to(backup_destinations_path, alert: t("flash.backup_run.gone")) unless backup.downloadable?

    AuditLog.record_access!(user: Current.user, action_name: "panel_backup.download", detail: backup.object_key)
    redirect_to backup.backup_destination.storage.presigned_url(backup.object_key, expires_in: DOWNLOAD_LINK_TTL.to_i),
                allow_other_host: true
  end
end

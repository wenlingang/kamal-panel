# The panel's own database copies: "Back up now", and downloading one through a link signed for a
# few minutes (the file goes straight from the bucket to the browser). A copy holds every user,
# audit and (encrypted) secret: admin only, and every run and download is audited.
class PanelBackupsController < ApplicationController
  authorize :manage, on: BackupDestination, only: %i[ create download ]

  include BackupDownload

  def create
    return redirect_to(backup_destinations_path, alert: t(".not_enabled")) unless InstanceSetting.current.panel_backup_enabled?
    # The job would drop a second copy while one runs (limits_concurrency); say so instead of "started".
    return redirect_to(backup_destinations_path, alert: t(".already_running")) if PanelBackup.in_progress.exists?

    PanelBackupJob.perform_later(Current.user)
    AuditLog.record_access!(user: Current.user, action_name: "panel_backup.run")
    redirect_to backup_destinations_path, notice: t(".started")
  end

  def download
    backup = PanelBackup.find(params[:id])
    return redirect_to(backup_destinations_path, alert: t("flash.backup_run.gone")) unless backup.downloadable?

    AuditLog.record_access!(user: Current.user, action_name: "panel_backup.download", detail: backup.object_key)
    return if send_backup(backup.backup_destination, backup.object_key)

    redirect_to backup_destinations_path, alert: t("flash.backup_run.gone")
  end
end

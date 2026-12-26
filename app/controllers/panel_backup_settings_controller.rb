# Settings → backup storage → the panel's own database: which destination it goes to (blank = off)
# and how many copies to keep. Admin only; audited.
class PanelBackupSettingsController < ApplicationController
  authorize :manage, on: BackupDestination, only: %i[ update ]

  def update
    setting = InstanceSetting.current
    setting.assign_attributes(params.expect(instance_setting: [ :panel_backup_destination_id, :panel_backup_keep ]))

    if !setting.changed?
      redirect_to backup_destinations_path
    elsif setting.save
      detail = setting.panel_backup_destination ? "#{setting.panel_backup_destination.name} · keep #{setting.panel_backup_keep}" : "off"
      AuditLog.record_access!(user: Current.user, action_name: "panel_backup.configure", detail:)
      redirect_to backup_destinations_path, notice: t(setting.panel_backup_enabled? ? ".enabled" : ".disabled")
    else
      redirect_to backup_destinations_path, alert: setting.errors.full_messages.to_sentence
    end
  end
end

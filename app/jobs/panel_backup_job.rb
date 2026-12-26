# A copy of the panel's own database (PanelBackupRunner): nightly from config/recurring.yml, or when
# an admin presses "Back up now". Shares the backups queue with accessory dumps.
class PanelBackupJob < ApplicationJob
  queue_as :backups

  # Two copies at once help nobody; the second one is dropped.
  limits_concurrency to: 1, key: ->(*) { "panel_backup" }, duration: 1.hour, on_conflict: :discard

  discard_on ActiveJob::DeserializationError

  def perform(user = nil, now: Time.current)
    fail_stale(now)
    PanelBackupRunner.call(InstanceSetting.current, user:, now:)
  end

  private
    # A copy the panel lost track of (it restarted mid-upload) would otherwise say "running" forever.
    def fail_stale(now)
      PanelBackup.where(state: "running").where(started_at: ...(now - PanelBackup::STALE_AFTER)).find_each do |backup|
        backup.update!(state: "failed", error: I18n.t("panel_backups.runner.interrupted"), finished_at: now)
      end
    end
end

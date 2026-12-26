# One copy of the panel's own database (PanelBackupRunner): running → succeeded (with the object it
# wrote) or failed (with why). Retention marks a removed copy pruned and keeps the row.
class PanelBackup < ApplicationRecord
  STATES = %w[running succeeded failed].freeze
  # A copy of a SQLite file takes seconds; one still "running" after this was cut off by a restart.
  STALE_AFTER = 1.hour

  belongs_to :backup_destination
  belongs_to :user, optional: true

  validates :state, inclusion: { in: STATES }

  # Running and not yet given up on (PanelBackupJob marks the stale ones failed).
  scope :in_progress, -> { where(state: "running").where(started_at: STALE_AFTER.ago..) }
  scope :recent_first, -> { order(started_at: :desc, id: :desc) }
  scope :downloadable, -> { where(state: "succeeded", pruned_at: nil).where.not(object_key: nil) }

  def running? = state == "running"
  def succeeded? = state == "succeeded"
  def failed? = state == "failed"
  def downloadable? = succeeded? && pruned_at.nil? && object_key.present?
  def scheduled? = user_id.nil?
end

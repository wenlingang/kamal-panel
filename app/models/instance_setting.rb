# Panel-wide settings: one row. Read through .current so callers never deal with "no row yet".
class InstanceSetting < ApplicationRecord
  # Where the panel's own database is copied every night (PanelBackupRunner); nil = off.
  belongs_to :panel_backup_destination, class_name: "BackupDestination", optional: true

  validates :panel_backup_destination, presence: true, if: -> { panel_backup_destination_id.present? }
  validates :panel_backup_keep, numericality: { only_integer: true, in: 1..90 }

  def self.current = first || create!

  def self.mcp_enabled? = current.mcp_enabled?

  def panel_backup_enabled? = panel_backup_destination_id.present?
end

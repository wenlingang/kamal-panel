# While a freeze is on, the panel refuses version-changing deploys of its app (or of every app), and
# the generated pre-deploy hook asks the panel first (GET /api/deploy_gate), so CI deploys stop too.
# Rollback is never frozen: it is the way out when a release goes wrong during a freeze.
class DeployFreeze < ApplicationRecord
  # The lengths offered on the form, in minutes; "until lifted" is an empty ends_at.
  DURATIONS = [ 60, 240, 720, 1440, 4320, 10080 ].freeze

  belongs_to :managed_app, optional: true
  belongs_to :user, optional: true

  validates :starts_at, presence: true
  validates :reason, length: { maximum: 200 }
  validate :ends_after_start

  scope :active, ->(now = Time.current) { where(starts_at: ..now).where("ends_at IS NULL OR ends_at > ?", now) }
  scope :current_or_upcoming, ->(now = Time.current) { where("ends_at IS NULL OR ends_at > ?", now) }
  scope :covering, ->(managed_app_id) { where(managed_app_id: [ nil, managed_app_id ]) }

  # The freeze holding this app's deploys right now (its own or a global one), if any.
  def self.active_for(managed_app, now = Time.current)
    active(now).covering(managed_app.id).order(:starts_at).first
  end

  def global? = managed_app_id.nil?
  def active?(now = Time.current) = starts_at <= now && (ends_at.nil? || ends_at > now)

  # Ending one that hasn't started yet cancels it outright: there is no valid end before its start.
  def end!(now = Time.current)
    starts_at > now ? destroy! : update!(ends_at: now)
  end

  private
    def ends_after_start
      errors.add(:ends_at, :after_start) if ends_at && starts_at && ends_at <= starts_at
    end
end

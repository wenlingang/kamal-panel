# A personal token for the MCP endpoint, acting as its user. Only the SHA256 digest is stored; the
# plain value ("kpm_" + 32 random bytes) is shown once. The "kpm_" prefix makes a leaked token easy
# for secret scanners to spot.
#
# Effective permission = the user's role policy ∩ the scope. Phase one only has "read".
class ApiToken < ApplicationRecord
  PREFIX = "kpm_".freeze
  SCOPES = %w[read].freeze
  DEFAULT_LIFETIME = 90.days
  LIFETIMES = [ 30, 90, 180, 365 ].freeze

  belongs_to :user

  validates :name, presence: true, length: { maximum: 50 }
  validates :scope, inclusion: { in: SCOPES }
  validates :token_digest, presence: true, uniqueness: true

  attribute :expires_at, :datetime, default: -> { DEFAULT_LIFETIME.from_now }

  scope :unrevoked, -> { where(revoked_at: nil) }

  def self.digest_for(token) = Digest::SHA256.hexdigest(token.to_s)

  # Returns [api_token, plain_token]. The plain token exists only in this return value.
  def self.issue!(user:, name:, days: nil)
    plain = PREFIX + SecureRandom.urlsafe_base64(32)
    days = days.to_i.presence_in(LIFETIMES)
    token = create!(user:, name:, token_digest: digest_for(plain),
                    expires_at: days ? days.days.from_now : DEFAULT_LIFETIME.from_now)
    [ token, plain ]
  end

  # The one check every MCP request applies: exists, not revoked, not expired, user not deactivated
  # (same meaning as Session.usable_by_id, so deactivating someone cuts their tokens off at once).
  def self.usable(plain)
    return nil if plain.blank? || !plain.start_with?(PREFIX)

    token = find_by(token_digest: digest_for(plain))
    token if token&.usable?
  end

  def revoked? = revoked_at.present?
  def expired? = expires_at <= Time.current
  def usable? = !revoked? && !expired? && !user.deactivated?
  def active? = !revoked? && !expired?

  def revoke! = update!(revoked_at: Time.current)

  # Written at most once a minute: a busy agent shouldn't turn every read into a write.
  def touch_usage!(ip)
    return if last_used_at && last_used_at > 1.minute.ago && last_used_ip == ip

    update_columns(last_used_at: Time.current, last_used_ip: ip)
  end
end

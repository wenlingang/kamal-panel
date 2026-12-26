# Two-step verification for one's own account: a TOTP secret from an authenticator app, plus
# single-use recovery codes for a lost phone. It is opt-in per person; an admin can only turn it off
# for someone else (UsersController#reset_two_factor), never read or set their secret.
module User::TwoFactor
  extend ActiveSupport::Concern

  RECOVERY_CODE_COUNT = 10
  # No 0/o, 1/l/i: people type these back from paper.
  RECOVERY_ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789".chars.freeze

  included do
    # The secret is what the phone has: anyone reading it from a database copy could produce codes.
    encrypts :otp_secret
    # SHA-256 of each unused recovery code. The codes are about 50 random bits and every guess goes
    # through the sign-in rate limits, so a slow hash would buy nothing.
    serialize :otp_recovery_digests, coder: JSON, type: Array
  end

  def two_factor_enabled? = otp_enabled_at.present?

  # Turns it on with a secret the person's app has just shown a valid code for. Returns the
  # recovery codes in plain text (shown once), or nil when the code is wrong.
  def enable_two_factor!(secret, code)
    step = Totp.matching_step(secret, code) or return nil

    codes = new_recovery_codes
    update!(otp_secret: secret, otp_enabled_at: Time.current, otp_last_step: step,
            otp_recovery_digests: codes.map { |c| recovery_digest(c) })
    codes
  end

  def disable_two_factor!
    update!(otp_secret: nil, otp_enabled_at: nil, otp_last_step: nil, otp_recovery_digests: [])
  end

  def regenerate_recovery_codes!
    new_recovery_codes.tap { |codes| update!(otp_recovery_digests: codes.map { |c| recovery_digest(c) }) }
  end

  def recovery_codes_left = Array(otp_recovery_digests).size

  # Checks a code from the app or a recovery code and uses it up. Returns :totp, :recovery or nil.
  # A TOTP code is good once: its step is recorded, and a code from that step or an earlier one is
  # refused afterwards, so a code seen over someone's shoulder can't be replayed within its window.
  def verify_two_factor!(code)
    return nil unless two_factor_enabled?

    code = code.to_s.strip
    if code.match?(/\A\d[\d\s]*\z/)
      step = Totp.matching_step(otp_secret, code) or return nil
      # Conditional update rather than read-then-write: two requests racing with the same code
      # both see the old step, but only one of them changes the row.
      used = User.where(id:).where("otp_last_step IS NULL OR otp_last_step < ?", step).update_all(otp_last_step: step)
      used == 1 ? :totp : nil
    else
      consume_recovery_code!(code) ? :recovery : nil
    end
  end

  private
    def new_recovery_codes
      Array.new(RECOVERY_CODE_COUNT) { SecureRandom.alphanumeric(10, chars: RECOVERY_ALPHABET).scan(/.{5}/).join("-") }
    end

    def recovery_digest(code) = Digest::SHA256.hexdigest(code.to_s.downcase.delete("- "))

    def consume_recovery_code!(code)
      digest = recovery_digest(code)
      with_lock do
        digests = Array(otp_recovery_digests)
        match = digests.find { |d| ActiveSupport::SecurityUtils.secure_compare(d, digest) } or return false
        update!(otp_recovery_digests: digests - [ match ])
      end
      true
    end
end

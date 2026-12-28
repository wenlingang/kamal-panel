# Time-based one-time passwords (RFC 6238, the 6-digit codes authenticator apps show), written out
# here instead of pulling in a gem: it is one HMAC and a base32 codec. SHA-1, 30-second steps and 6
# digits are what every authenticator app assumes when the otpauth URI does not say otherwise.
module Totp
  STEP = 30
  DIGITS = 6
  # A code from the step before or after is accepted too: phones' clocks drift, and a code typed in
  # the last seconds of its step arrives in the next one.
  DRIFT = 1
  ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".freeze

  module_function

  # 160 random bits, the key size RFC 4226 recommends, as unpadded base32 (32 characters).
  def generate_secret = base32_encode(SecureRandom.random_bytes(20))

  def step_at(time) = time.to_i / STEP

  def code_for(secret, step)
    digest = OpenSSL::HMAC.digest("SHA1", base32_decode(secret), [ step ].pack("Q>"))
    offset = digest.getbyte(-1) & 0x0f
    value = digest.byteslice(offset, 4).unpack1("N") & 0x7fffffff
    (value % 10**DIGITS).to_s.rjust(DIGITS, "0")
  end

  # The step the code belongs to, or nil. Callers record the step so the same code (or an older one)
  # can't be used twice.
  def matching_step(secret, code, at: Time.current)
    code = code.to_s.gsub(/\s/, "")
    return nil unless code.match?(/\A\d{#{DIGITS}}\z/)

    now = step_at(at)
    (now - DRIFT..now + DRIFT).find { |step| ActiveSupport::SecurityUtils.secure_compare(code_for(secret, step), code) }
  end

  # What the QR code holds. Authenticator apps show "issuer (account)". Spaces must be %20: some apps
  # show the "+" of form encoding as it is ("Kamal+Panel").
  def provisioning_uri(secret, account:, issuer:)
    label = ERB::Util.url_encode("#{issuer}:#{account}")
    query = URI.encode_www_form(secret:, issuer:, algorithm: "SHA1", digits: DIGITS, period: STEP).gsub("+", "%20")
    "otpauth://totp/#{label}?#{query}"
  end

  def base32_encode(bytes)
    bytes.unpack1("B*").scan(/.{1,5}/).map { |bits| ALPHABET[bits.ljust(5, "0").to_i(2)] }.join
  end

  # Spaces and lower case are allowed, since people copy the key by hand.
  def base32_decode(text)
    bits = text.to_s.upcase.delete(" =").each_char.map do |char|
      index = ALPHABET.index(char) or raise ArgumentError, "not base32"
      index.to_s(2).rjust(5, "0")
    end.join
    [ bits[0, bits.length / 8 * 8] ].pack("B*")
  end
end

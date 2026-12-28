require "test_helper"

class TotpTest < ActiveSupport::TestCase
  # RFC 6238 appendix B, SHA-1, the ASCII key "12345678901234567890" (last 6 of the 8 digits).
  RFC_SECRET = Totp.base32_encode("12345678901234567890")

  test "matches the RFC 6238 test vectors" do
    { 59 => "287082", 1_111_111_109 => "081804", 1_111_111_111 => "050471",
      1_234_567_890 => "005924", 2_000_000_000 => "279037" }.each do |time, code|
      assert_equal code, Totp.code_for(RFC_SECRET, Totp.step_at(time)), "at #{time}"
    end
  end

  test "base32 round-trips and tolerates spaces and lower case" do
    bytes = SecureRandom.random_bytes(20)
    encoded = Totp.base32_encode(bytes)
    assert_equal 32, encoded.length
    assert_equal bytes, Totp.base32_decode(encoded.downcase.scan(/.{4}/).join(" "))
  end

  test "accepts one step of drift either way, not two" do
    secret = Totp.generate_secret
    now = Time.current
    step = Totp.step_at(now)

    assert_equal step - 1, Totp.matching_step(secret, Totp.code_for(secret, step - 1), at: now)
    assert_equal step + 1, Totp.matching_step(secret, Totp.code_for(secret, step + 1), at: now)
    assert_nil Totp.matching_step(secret, Totp.code_for(secret, step - 2), at: now)
    assert_nil Totp.matching_step(secret, "abcdef", at: now)
    assert_nil Totp.matching_step(secret, "", at: now)
  end

  test "the provisioning URI carries the secret and issuer" do
    uri = Totp.provisioning_uri("ABCD", account: "a+b@example.com", issuer: "Kamal Panel")
    assert_equal "otpauth://totp/Kamal%20Panel%3Aa%2Bb%40example.com?secret=ABCD&issuer=Kamal%20Panel&algorithm=SHA1&digits=6&period=30", uri
  end
end

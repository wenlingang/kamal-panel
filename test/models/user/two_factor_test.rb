require "test_helper"

class User::TwoFactorTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email_address: "otp@example.com", password: "secret123456", role: "ops")
    @secret = Totp.generate_secret
  end

  def current_code(offset = 0) = Totp.code_for(@secret, Totp.step_at(Time.current) + offset)

  test "enabling needs a valid code and returns ten recovery codes" do
    assert_nil @user.enable_two_factor!(@secret, "000000") unless current_code == "000000"
    assert_not @user.reload.two_factor_enabled?

    codes = @user.enable_two_factor!(@secret, current_code)
    assert_equal 10, codes.size
    assert @user.reload.two_factor_enabled?
    assert_equal 10, @user.recovery_codes_left
    assert_not_includes @user.otp_recovery_digests.join, codes.first, "only digests are stored"
  end

  test "the secret is encrypted at rest" do
    @user.enable_two_factor!(@secret, current_code)
    raw = User.connection.select_value("SELECT otp_secret FROM users WHERE id = #{@user.id}")
    assert_not_includes raw, @secret
  end

  test "a TOTP code works once, and an older one is refused after a newer one" do
    @user.enable_two_factor!(@secret, current_code(-1))

    assert_equal :totp, @user.verify_two_factor!(current_code)
    assert_nil @user.reload.verify_two_factor!(current_code), "replaying the same code"
    assert_nil @user.reload.verify_two_factor!(current_code(-1)), "an earlier step"
  end

  test "a recovery code works once, in any case and with or without the dash" do
    codes = @user.enable_two_factor!(@secret, current_code)

    assert_equal :recovery, @user.verify_two_factor!(" #{codes.first.upcase.delete("-")} ")
    assert_nil @user.reload.verify_two_factor!(codes.first)
    assert_equal 9, @user.recovery_codes_left
  end

  test "regenerating replaces every recovery code" do
    old = @user.enable_two_factor!(@secret, current_code)
    new_codes = @user.regenerate_recovery_codes!

    assert_nil @user.reload.verify_two_factor!(old.last)
    assert_equal :recovery, @user.reload.verify_two_factor!(new_codes.last)
  end

  test "disabling clears everything, and nothing verifies while it is off" do
    codes = @user.enable_two_factor!(@secret, current_code(-1))
    @user.disable_two_factor!

    assert_nil @user.reload.otp_secret
    assert_nil @user.verify_two_factor!(current_code)
    assert_nil @user.verify_two_factor!(codes.first)
  end
end

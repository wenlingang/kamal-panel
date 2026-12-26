require "test_helper"

class TwoFactorLoginsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "otp@example.com", password: "secret123456", role: "ops")
    @secret = Totp.generate_secret
    @codes = @user.enable_two_factor!(@secret, code(-1))
  end

  def code(offset = 0) = Totp.code_for(@secret, Totp.step_at(Time.current) + offset)

  def sign_in_with_password(remember: false)
    post session_path, params: { email_address: @user.email_address, password: "secret123456",
                                 remember_me: remember ? "1" : "0" }
  end

  test "the right password alone does not sign in" do
    sign_in_with_password
    assert_redirected_to new_two_factor_login_path
    assert_nil cookies[:session_id].presence
    assert_equal 0, @user.sessions.count

    get root_path
    assert_redirected_to new_session_path
  end

  test "a code from the app finishes the sign-in, keeping remember me" do
    sign_in_with_password(remember: true)
    get new_two_factor_login_path
    assert_response :success

    post two_factor_login_path, params: { code: code }
    assert_redirected_to root_path
    session = @user.sessions.sole
    assert_in_delta Session::REMEMBERED_FOR.from_now, session.expires_at, 5

    get root_path
    assert_response :success
  end

  test "a recovery code works once and is audited" do
    sign_in_with_password
    assert_difference -> { AuditLog.where(action_name: "user.use_recovery_code").count }, 1 do
      post two_factor_login_path, params: { code: @codes.first }
    end
    assert_redirected_to root_path
    assert_equal 9, @user.reload.recovery_codes_left
  end

  test "a wrong code is refused and keeps the pending login" do
    sign_in_with_password
    post two_factor_login_path, params: { code: "abcdef" }
    assert_response :unprocessable_entity
    assert_equal 0, @user.sessions.count

    post two_factor_login_path, params: { code: code }
    assert_redirected_to root_path
  end

  test "without a pending login there is nothing to finish" do
    post two_factor_login_path, params: { code: code }
    assert_redirected_to new_session_path
    assert_equal 0, @user.sessions.count
  end

  test "the pending login expires" do
    sign_in_with_password
    travel TwoFactorLoginsController::PENDING_FOR + 1.second do
      post two_factor_login_path, params: { code: code }
    end
    assert_redirected_to new_session_path
    assert_equal 0, @user.sessions.count
  end

  test "a password change in between drops the pending login" do
    sign_in_with_password
    @user.update!(password: "another-password-1")
    post two_factor_login_path, params: { code: code }
    assert_redirected_to new_session_path
    assert_equal 0, @user.sessions.count
  end

  test "too many wrong codes lock the account's second step, from any browser" do
    sign_in_with_password
    TwoFactorLoginsController::FAILURES.times { post two_factor_login_path, params: { code: "zzzzzz" } }
    assert_redirected_to new_session_path

    # A fresh password step (another browser, another address) doesn't get a new counter.
    reset!
    sign_in_with_password
    post two_factor_login_path, params: { code: code }
    assert_redirected_to new_session_path
    assert_equal 0, @user.sessions.count
  end

  test "accounts without two-step verification sign in with the password as before" do
    @user.disable_two_factor!
    sign_in_with_password
    assert_redirected_to root_path
    assert_equal 1, @user.sessions.count
  end

  test "a deactivated account gets no pending login" do
    @user.deactivate!
    sign_in_with_password
    assert_response :unprocessable_entity
  end
end

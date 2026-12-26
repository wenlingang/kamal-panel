require "test_helper"

class AccountTwoFactorsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "otp@example.com", password: "secret123456", role: "ops")
    sign_in_as @user
  end

  def setup_secret
    get new_account_two_factor_path
    assert_response :success
    assert_select ".qr-code img[src^='data:image/svg+xml;base64,']"
    session[:otp_setup]["secret"]
  end

  test "turning it on takes a code from the scanned secret and the password" do
    secret = setup_secret
    other = @user.sessions.create!

    post account_two_factor_path, params: { code: Totp.code_for(secret, Totp.step_at(Time.current)),
                                            current_password: "secret123456" }
    assert_redirected_to account_two_factor_path
    assert @user.reload.two_factor_enabled?
    assert_not Session.exists?(other.id), "other sessions end"
    assert AuditLog.exists?(action_name: "user.enable_two_factor", user: @user)

    follow_redirect!
    assert_select "pre.mono", text: /\A([a-z2-9]{5}-[a-z2-9]{5}\n){9}[a-z2-9]{5}-[a-z2-9]{5}\z/
  end

  test "a wrong password or code turns nothing on" do
    secret = setup_secret
    post account_two_factor_path, params: { code: Totp.code_for(secret, Totp.step_at(Time.current)), current_password: "nope" }
    assert_response :unprocessable_entity
    post account_two_factor_path, params: { code: "12345", current_password: "secret123456" }
    assert_response :unprocessable_entity
    assert_not @user.reload.two_factor_enabled?
  end

  test "turning it off needs the password and a code" do
    secret = Totp.generate_secret
    @user.enable_two_factor!(secret, Totp.code_for(secret, Totp.step_at(Time.current) - 1))

    delete account_two_factor_path, params: { current_password: "secret123456", code: "000000x" }
    assert_response :unprocessable_entity
    assert @user.reload.two_factor_enabled?

    delete account_two_factor_path, params: { current_password: "secret123456",
                                              code: Totp.code_for(secret, Totp.step_at(Time.current)) }
    assert_redirected_to account_two_factor_path
    assert_not @user.reload.two_factor_enabled?
  end

  test "new recovery codes need the password" do
    secret = Totp.generate_secret
    old = @user.enable_two_factor!(secret, Totp.code_for(secret, Totp.step_at(Time.current)))

    post recovery_codes_account_two_factor_path, params: { current_password: "nope" }
    assert_response :unprocessable_entity

    post recovery_codes_account_two_factor_path, params: { current_password: "secret123456" }
    assert_redirected_to account_two_factor_path
    assert_nil @user.reload.verify_two_factor!(old.first)
  end

  test "the page renders in both states and both languages" do
    get account_two_factor_path
    assert_response :success
    secret = Totp.generate_secret
    @user.enable_two_factor!(secret, Totp.code_for(secret, Totp.step_at(Time.current)))
    @user.update!(locale: "en")
    get account_two_factor_path
    assert_response :success
    assert_select "h1", "Two-step verification"
  end

  test "a setup secret left in the browser by someone else is not reused" do
    secret = setup_secret
    other = User.create!(email_address: "next@example.com", password: "secret123456", role: "ops")
    sign_in_as other

    get new_account_two_factor_path
    assert_not_equal secret, session[:otp_setup]["secret"]
    post account_two_factor_path, params: { code: Totp.code_for(secret, Totp.step_at(Time.current)),
                                            current_password: "secret123456" }
    assert_response :unprocessable_entity
    assert_not other.reload.two_factor_enabled?
  end
end

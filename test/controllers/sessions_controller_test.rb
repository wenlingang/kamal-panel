require "test_helper"

class SessionsControllerTest < ActionDispatch::IntegrationTest
  # sessions#create has a rate_limit (10 per 3 minutes, per IP), and the counter is stored in
  # Rails.cache, which integration tests don't clear between themselves. This file has both "login
  # failed" and "rate limited" cases; without clearing, the latter would push the former over the
  # threshold, and the failure would look like "the login logic is broken" when it's really just the
  # count accumulated by the previous case. application_system_test_case.rb has long cleared it
  # before every case for the same reason.
  setup do
    Rails.cache.clear
    @user = User.take
  end

  test "create with valid credentials" do
    post session_path, params: { email_address: @user.email_address, password: "password" }

    assert_redirected_to root_path
    assert cookies[:session_id]
  end

  test "the session expires on the server, whatever the cookie says" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    session = @user.sessions.order(:id).last
    assert_in_delta Session::UNREMEMBERED_FOR.from_now, session.expires_at, 5

    # A browser restoring its last session brings a "session" cookie back; the row decides.
    session.update!(expires_at: 1.minute.ago)
    get root_path
    assert_redirected_to new_session_path
  end

  test "create with invalid credentials" do
    post session_path, params: { email_address: @user.email_address, password: "wrong" }

    assert_response :unprocessable_entity
    assert_nil cookies[:session_id]
  end

  test "a deactivated user cannot sign in" do
    user = User.create!(email_address: "gone@example.com", password: "secret123456", role: "ops")
    user.deactivate!

    post session_path, params: { email_address: "gone@example.com", password: "secret123456" }

    assert_response :unprocessable_entity
    assert_equal "邮箱地址或密码不正确。", flash[:alert],
      "do not tell them 'this account is deactivated' -- that would confirm to an unauthenticated person that the email exists"
  end

  test "a signed-in user is signed out on the next request after being deactivated" do
    user = User.create!(email_address: "gone@example.com", password: "secret123456", role: "ops")
    sign_in_as user
    get root_path
    assert_response :success

    user.deactivate!

    get root_path
    assert_redirected_to new_session_path
  end

  # From this test's browser, or from another one (an attacker's, without this browser's cookies).
  def guess_from_many_addresses(times, browser: self)
    email = @user.email_address
    times.times do |i|
      browser.post session_path, params: { email_address: email, password: "wrong" },
                                 headers: { "REMOTE_ADDR" => "10.0.#{i / 200}.#{i % 200 + 1}" }
    end
  end

  test "guessing one account's password is limited across addresses" do
    guess_from_many_addresses(SessionsController::ACCOUNT_FAILURES)
    post session_path, params: { email_address: @user.email_address.upcase, password: "password" },
                       headers: { "REMOTE_ADDR" => "10.9.9.9" }

    assert_redirected_to new_session_path
    assert_nil cookies[:session_id]
  end

  test "a browser that signed in to the account before still gets in while it is being guessed" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    delete session_path

    guess_from_many_addresses(SessionsController::ACCOUNT_FAILURES, browser: open_session)
    post session_path, params: { email_address: @user.email_address, password: "password" },
                       headers: { "REMOTE_ADDR" => "10.9.9.9" }

    assert_redirected_to root_path
  end

  test "a known browser has a limit of its own" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    delete session_path

    guess_from_many_addresses(SessionsController::ACCOUNT_FAILURES)
    post session_path, params: { email_address: @user.email_address, password: "password" },
                       headers: { "REMOTE_ADDR" => "10.9.9.9" }

    assert_redirected_to new_session_path
  end

  test "changing the password forgets the browsers that knew the old one" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    delete session_path
    @user.update!(password: "another-secret-123")

    # Guesses from elsewhere, then this browser (no longer known) is limited like any other.
    Rails.cache.write("sessions/failures/#{Digest::SHA256.hexdigest(@user.email_address)}",
                      SessionsController::ACCOUNT_FAILURES, expires_in: 1.minute)
    post session_path, params: { email_address: @user.email_address, password: "another-secret-123" }

    assert_redirected_to new_session_path
  end

  test "successful sign-ins don't count toward the account limit" do
    (SessionsController::ACCOUNT_FAILURES + 1).times do |i|
      post session_path, params: { email_address: @user.email_address, password: "password" },
                         headers: { "REMOTE_ADDR" => "10.1.0.#{i + 1}" }
      assert_redirected_to root_path
      delete session_path
    end
  end

  test "the session cookie is Secure over HTTPS" do
    https!
    post session_path, params: { email_address: @user.email_address, password: "password" }

    assert_match(/session_id=[^;]+;.*secure/i, Array(response.headers["Set-Cookie"]).join("\n"))
  end
end

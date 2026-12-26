class SessionsController < ApplicationController
  allow_unauthenticated_access only: %i[ new create ]
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_session_path, alert: I18n.t("flash.rate_limited") }

  # Per account too: the per-IP limit alone lets someone with many addresses keep guessing one
  # account's password. Only failures count. A browser that signed in to the account before (with
  # its current password) has a counter of its own, so someone guessing elsewhere can't lock its
  # owner out, and that browser can't guess without limit either.
  ACCOUNT_FAILURES = 20
  ACCOUNT_WINDOW = 15.minutes

  def new
    redirect_to setup_path if FirstRunSetup.needed?
  end

  def create
    email = params[:email_address].to_s.strip.downcase
    if account_limited?(email)
      return redirect_to new_session_path, alert: t("flash.rate_limited")
    end

    user = User.authenticate_by(params.permit(:email_address, :password))

    # A deactivated account and a wrong password get the same message: treating them differently
    # would confirm to an unauthenticated person that this email exists.
    if user && !user.deactivated? && user.two_factor_enabled?
      # The password was right, but this browser is not signed in yet: it gets a pending login,
      # finished with a code by TwoFactorLoginsController. The known-device cookie waits too, so a
      # password alone never earns a failure counter of its own.
      session[:pending_login] = { "user_id" => user.id, "remember" => params[:remember_me] == "1",
                                  "at" => Time.current.to_i, "salt" => user.password_salt.last(10) }
      redirect_to new_two_factor_login_path
    elsif user && !user.deactivated?
      remember_device_for(user)
      start_new_session_for user, remember: params[:remember_me] == "1"
      redirect_to after_authentication_url
    else
      count_failure(email)
      flash.now[:alert] = t("flash.bad_credentials")
      render :new, status: :unprocessable_entity
    end
  end

  def destroy
    terminate_session
    redirect_to new_session_path, status: :see_other
  end

  private
    def failures_key(email, device = nil)
      "sessions/failures/#{Digest::SHA256.hexdigest([ email, device ].compact.join("/"))}"
    end

    def account_limited?(email)
      Rails.cache.read(failures_key(email, known_device(email))).to_i >= ACCOUNT_FAILURES
    end

    def count_failure(email)
      [ nil, known_device(email) ].uniq.each do |device|
        Rails.cache.increment(failures_key(email, device), 1, expires_in: ACCOUNT_WINDOW)
      end
    end

    # The device id from this browser's known_account cookie, when it was set for this account and
    # its current password: a password change (or a cookie copied to another account) drops it.
    def known_device(email)
      user_id, device, salt = cookies.signed[:known_account]
      return nil if device.blank?

      user = User.find_by(email_address: email)
      device if user && user.id == user_id && ActiveSupport::SecurityUtils.secure_compare(user.password_salt.last(10), salt.to_s)
    end
end

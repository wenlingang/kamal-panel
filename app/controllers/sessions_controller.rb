class SessionsController < ApplicationController
  allow_unauthenticated_access only: %i[ new create ]
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_session_path, alert: I18n.t("flash.rate_limited") }

  # Per account too: the per-IP limit alone lets someone with many addresses keep guessing one
  # account's password. Only failures count, and a browser that has signed in to the account before
  # is let through, so someone guessing can't lock its owner out.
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
    if user && !user.deactivated?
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
    def failures_key(email) = "sessions/failures/#{Digest::SHA256.hexdigest(email)}"

    def account_limited?(email)
      return false if Rails.cache.read(failures_key(email)).to_i < ACCOUNT_FAILURES

      known = cookies.signed[:known_account]
      known.blank? || known != User.find_by(email_address: email)&.id
    end

    def count_failure(email)
      Rails.cache.increment(failures_key(email), 1, expires_in: ACCOUNT_WINDOW)
    end

    def remember_device_for(user)
      cookies.signed[:known_account] = { value: user.id, expires: 1.year, httponly: true, same_site: :lax,
                                         secure: request.ssl? }
    end
end

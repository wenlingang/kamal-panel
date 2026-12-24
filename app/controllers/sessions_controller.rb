class SessionsController < ApplicationController
  allow_unauthenticated_access only: %i[ new create ]
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_session_path, alert: I18n.t("flash.rate_limited") }
  # Per account too: the per-IP limit alone lets someone with many addresses keep guessing one
  # account's password.
  rate_limit to: 20, within: 15.minutes, only: :create, name: "account",
             by: -> { params[:email_address].to_s.strip.downcase },
             with: -> { redirect_to new_session_path, alert: I18n.t("flash.rate_limited") }

  def new
    redirect_to setup_path if FirstRunSetup.needed?
  end

  def create
    user = User.authenticate_by(params.permit(:email_address, :password))

    # A deactivated account and a wrong password get the same message: treating them differently
    # would confirm to an unauthenticated person that this email exists.
    if user && !user.deactivated?
      start_new_session_for user, remember: params[:remember_me] == "1"
      redirect_to after_authentication_url
    else
      flash.now[:alert] = t("flash.bad_credentials")
      render :new, status: :unprocessable_entity
    end
  end

  def destroy
    terminate_session
    redirect_to new_session_path, status: :see_other
  end
end

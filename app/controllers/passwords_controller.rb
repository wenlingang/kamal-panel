class PasswordsController < ApplicationController
  allow_unauthenticated_access
  before_action :set_user_by_token, only: %i[ edit update ]
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_password_path, alert: I18n.t("flash.rate_limited") }

  def new
  end

  def create
    if user = User.find_by(email_address: params[:email_address])
      PasswordsMailer.reset(user).deliver_later
    end

    redirect_to new_session_path, notice: t("flash.password.reset_sent")
  end

  def edit
  end

  def update
    # has_secure_password ignores an empty password, so a blank submit would report success (and
    # sign everyone out) without changing anything.
    if params[:password].blank?
      return redirect_to edit_password_path(params[:token]), alert: t("flash.password.blank")
    end

    if @user.update(params.permit(:password, :password_confirmation))
      @user.sessions.destroy_all
      @user.revoke_api_tokens!
      redirect_to new_session_path, notice: t("flash.password.reset_done")
    else
      # Retrying over and over is the most common dead loop on this kind of page.
      redirect_to edit_password_path(params[:token]),
                  alert: @user.errors.full_messages.to_sentence.presence || t("flash.password.mismatch")
    end
  end

  private
    def set_user_by_token
      @user = User.find_by_password_reset_token!(params[:token])
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      redirect_to new_password_path, alert: t("flash.password.bad_token")
    end
end

# The second step of signing in. SessionsController#create checked the password and left a pending
# login in the (encrypted) Rails session; here the code from the authenticator app, or a recovery
# code, finishes it. Nothing here signs anyone in without that pending login.
class TwoFactorLoginsController < ApplicationController
  allow_unauthenticated_access
  rate_limit to: 10, within: 3.minutes, only: :create,
             with: -> { redirect_to new_session_path, alert: I18n.t("flash.rate_limited") }

  # How long the pending login waits for the code.
  PENDING_FOR = 5.minutes
  # Wrong codes per account, wherever they come from. Someone who has the password can't get a
  # fresh counter by switching browser or address: each guess covers three codes out of a million,
  # so this caps their odds at well under 1% a day. The account's owner, who has the phone, is
  # held up for the same window at worst.
  FAILURES = 5
  WINDOW = 15.minutes

  before_action :load_pending_login

  def new
  end

  def create
    return reject_locked if locked?

    method = @user.verify_two_factor!(params[:code])
    unless method
      # Counted after the check, so racing requests could each slip one guess past the limit; at
      # most one per Puma thread, which the per-IP rate limit above bounds anyway.
      failures = Rails.cache.increment(failures_key, 1, expires_in: WINDOW).to_i
      return reject_locked if failures >= FAILURES

      flash.now[:alert] = t("flash.two_factor.bad_code")
      return render :new, status: :unprocessable_entity
    end

    pending = session.delete(:pending_login)
    Rails.cache.delete(failures_key)
    if method == :recovery
      AuditLog.record_access!(user: @user, action_name: "user.use_recovery_code", target_user: @user,
                              detail_key: "user.recovery_codes_left", detail_args: { count: @user.recovery_codes_left })
    end
    remember_device_for(@user)
    start_new_session_for @user, remember: pending["remember"]
    redirect_to after_authentication_url
  end

  private
    # The pending login is good for one account, for PENDING_FOR, and only while the password it
    # was checked against is still the current one.
    def load_pending_login
      pending = session[:pending_login]
      user = User.find_by(id: pending["user_id"]) if pending.is_a?(Hash)
      if user.nil? || user.deactivated? || !user.two_factor_enabled? || pending["at"].to_i < PENDING_FOR.ago.to_i ||
         !ActiveSupport::SecurityUtils.secure_compare(user.password_salt.last(10), pending["salt"].to_s)
        session.delete(:pending_login)
        return redirect_to new_session_path, alert: (t("flash.two_factor.expired") if pending)
      end
      @user = user
    end

    def failures_key = "two_factor/failures/#{@user.id}"

    def locked? = Rails.cache.read(failures_key).to_i >= FAILURES

    def reject_locked
      session.delete(:pending_login)
      redirect_to new_session_path, alert: t("flash.two_factor.locked", minutes: WINDOW.in_minutes.to_i)
    end
end

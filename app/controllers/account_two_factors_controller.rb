# Two-step verification for your own account (account → two-step verification). Like
# AccountPasswordsController it takes no user id, so there is nothing to authorize; every change
# asks for the current password, so a session left open on someone else's screen can't turn it
# off, or turn it on with the other person's phone.
class AccountTwoFactorsController < ApplicationController
  rate_limit to: 10, within: 3.minutes, only: %i[ create destroy recovery_codes ],
             with: -> { redirect_to account_two_factor_path, alert: I18n.t("flash.rate_limited") }

  before_action :redirect_if_enabled, only: %i[ new create ]
  before_action :redirect_unless_enabled, only: %i[ destroy recovery_codes ]

  def show
    @user = Current.user
  end

  # The secret waits in the (encrypted) Rails session until the app has shown a valid code for it:
  # nothing is saved for a QR code that was never scanned.
  def new
    @secret = setup_secret || Totp.generate_secret
    # Tied to the account: the Rails session outlives signing out, and a secret someone else saw
    # on a shared browser must not be offered to the next person signing in there.
    session[:otp_setup] = { "user_id" => Current.user.id, "secret" => @secret }
    @uri = Totp.provisioning_uri(@secret, account: Current.user.email_address, issuer: "Kamal Panel")
  end

  def create
    user = Current.user
    secret = setup_secret
    return redirect_to new_account_two_factor_path if secret.blank?
    return reject_new(t("flash.password.wrong_current")) unless user.authenticate(params[:current_password].to_s)

    codes = user.enable_two_factor!(secret, params[:code])
    return reject_new(t("flash.two_factor.bad_code")) unless codes

    session.delete(:otp_setup)
    # Turning it on usually means worrying the password is out: other sessions end, the one doing
    # this stays.
    user.sessions.where.not(id: Current.session.id).destroy_all
    AuditLog.record_access!(user:, action_name: "user.enable_two_factor", target_user: user)
    redirect_to account_two_factor_path, notice: t("flash.two_factor.enabled"), flash: { recovery_codes: codes }
  end

  # Turning it off needs the password and a current code (or a recovery code).
  def destroy
    user = Current.user
    return reject_show(t("flash.password.wrong_current")) unless user.authenticate(params[:current_password].to_s)
    return reject_show(t("flash.two_factor.bad_code")) unless user.verify_two_factor!(params[:code])

    user.disable_two_factor!
    AuditLog.record_access!(user:, action_name: "user.disable_two_factor", target_user: user)
    redirect_to account_two_factor_path, notice: t("flash.two_factor.disabled")
  end

  # New recovery codes replace all the old ones (after printing them, or using some up).
  def recovery_codes
    user = Current.user
    return reject_show(t("flash.password.wrong_current")) unless user.authenticate(params[:current_password].to_s)

    codes = user.regenerate_recovery_codes!
    AuditLog.record_access!(user:, action_name: "user.regenerate_recovery_codes", target_user: user)
    redirect_to account_two_factor_path, notice: t("flash.two_factor.codes_regenerated"), flash: { recovery_codes: codes }
  end

  private
    def setup_secret
      setup = session[:otp_setup]
      setup["secret"] if setup.is_a?(Hash) && setup["user_id"] == Current.user.id
    end

    def redirect_if_enabled
      redirect_to account_two_factor_path if Current.user.two_factor_enabled?
    end

    def redirect_unless_enabled
      redirect_to account_two_factor_path unless Current.user.two_factor_enabled?
    end

    def reject_new(message)
      new
      flash.now[:alert] = message
      render :new, status: :unprocessable_entity
    end

    def reject_show(message)
      show
      flash.now[:alert] = message
      render :show, status: :unprocessable_entity
    end
end

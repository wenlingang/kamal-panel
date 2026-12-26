class ManagedAppPolicy
  def initialize(user, managed_app = nil)
    @user = user
    @managed_app = managed_app
  end

  def show? = true

  def act? = !deactivated? && (user.admin? || (user.developer? && member?))

  def view_logs? = !deactivated? && (act? || user.ops?)

  def regenerate_hook_token? = act?

  def create_app?     = user.admin?

  def assign_credentials? = user.admin?

  # deploy.yml (ERB), the destination overlay, .kamal/secrets and hooks all run as code on the panel
  # host, the repository decides which code the admin's Git token reads, and public_status publishes
  # the app anonymously. Members keep deploying and acting; changing these takes an admin.
  def configure? = !deactivated? && user.admin?

  # Deactivating releases the credential binding, and credentials are managed exclusively by admin
  # (design 12).
  def deactivate? = user.admin?
  def manage_members? = user.admin?

  # once it is written back into the action class, the authorization rule lives in two places at
  # once.
  #
  # Changing the hosts themselves (replacing the kamal-proxy every app on the host shares,
  # installing Docker as root) reaches past the app a member is trusted with: admins only.
  def run?(action_class)
    return !deactivated? && user.admin? if action_class.changes_host?

    action_class.mutating? ? act? : view_logs?
  end

  private
    attr_reader :user, :managed_app

    def member? = managed_app.present? && managed_app.member_ids.include?(user.id)

    def deactivated? = managed_app.present? && managed_app.deactivated?
end

# Deploy freezes stop every deploy of an app (or of all apps), so only admin sets and lifts them.
class DeployFreezePolicy
  def initialize(user, subject = nil)
    @user = user
    @subject = subject
  end

  def manage? = user.admin?

  private
    attr_reader :user, :subject
end

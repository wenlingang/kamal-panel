# With config_from_git, the repository's deploy.yml at the target version replaces the stored one
# before the deploy is queued (from the deploy page, or when a protected app's deploy is approved).
# Anything short of a file that parses refuses the deploy: going ahead with the stale copy is
# exactly what the setting is there to prevent. Returns nil when the deploy may go ahead, or the
# alert to show.
class RepoConfigAdoption
  def self.call(...) = new(...).call

  def initialize(managed_app, version, user:)
    @managed_app = managed_app
    @version = version
    @user = user
  end

  def call
    return nil unless managed_app.config_from_git?
    # Turned on but the Git link is gone: refuse rather than silently deploy the stored copy.
    return I18n.t("git_config.flash.not_configured") unless managed_app.git_configured?

    diff = GitConfigDiff.new(managed_app, version)
    return I18n.t("git_config.flash.fetch_failed", reason: diff.error.message) if diff.error
    if diff.missing?
      return I18n.t("git_config.flash.missing", path: diff.files.find { |f| f.status == :missing_in_repo }.path)
    end
    return nil unless diff.changed?
    return I18n.t("git_config.flash.not_on_default_branch") unless user&.admin? || on_default_branch?

    changed = diff.files.reject { |file| file.status == :same }.map(&:path)
    if managed_app.update(config_yaml: diff.repo_config_yaml, destination_config_yaml: diff.repo_destination_config_yaml)
      AuditLog.record_access!(user:, action_name: "app.update", managed_app:,
                              detail_key: "app.config_from_git",
                              detail_args: { "version" => version, "paths" => changed.join(", ") })
      nil
    else
      reason = managed_app.errors.full_messages.to_sentence
      managed_app.reload
      I18n.t("git_config.flash.invalid", reason:)
    end
  end

  private
    attr_reader :managed_app, :version, :user

    # Members can't edit deploy.yml in the panel (ManagedAppPolicy#configure?); their way to change
    # it is getting it merged. Any other ref (a feature branch, a fork's pull request head) could
    # carry ERB nobody reviewed, and adopting it runs that on the panel host.
    def on_default_branch?
      client = managed_app.git_client
      client.compare(client.default_branch, version)[:total].zero?
    rescue GitProviders::Error
      false
    end
end

class RepoConfigAdoption
  def self.call(...) = new(...).call

  # requester: whoever asked for the deploy when someone else (user) approves it. Both count: an admin
  # approving a member's request must not wave through a config only the member has seen.
  # ref: the full commit to read the config at, when the caller has one (AutoDeploy). A short sha used
  # as a ref could also name a branch or tag someone pushed with that name.
  def initialize(managed_app, version, user:, requester: nil, ref: nil)
    @managed_app = managed_app
    @version = version
    @ref = ref
    @user = user
    @requester = requester
  end

  def call
    return nil unless managed_app.config_from_git?
    return I18n.t("git_config.flash.not_configured") unless managed_app.git_configured?

    ref = @ref || version
    # A tag or short sha can move between reading the file and checking the branch; pin one commit.
    ref = managed_app.git_client.commit(version).sha if restricted? && @ref.nil?

    diff = GitConfigDiff.new(managed_app, ref)
    return I18n.t("git_config.flash.fetch_failed", reason: diff.error.message) if diff.error
    if diff.missing?
      return I18n.t("git_config.flash.missing", path: diff.files.find { |f| f.status == :missing_in_repo }.path)
    end
    return nil unless diff.changed?
    return I18n.t("git_config.flash.not_on_default_branch") if restricted? && !on_default_branch?(ref)

    changed = diff.files.reject { |file| file.status == :same }.map(&:path)
    managed_app.config_version_source = "git"
    managed_app.config_version_user = user
    if managed_app.update(config_yaml: diff.repo_config_yaml, destination_config_yaml: diff.repo_destination_config_yaml)
      AuditLog.record_access!(user:, action_name: "app.update", managed_app:,
                              detail_key: "app.config_from_git",
                              detail_args: { "version" => version, "paths" => changed.join(", ") })
      nil
    else
      reason = managed_app.errors.full_messages.to_sentence
      managed_app.config_version_source = managed_app.config_version_user = nil
      managed_app.reload
      I18n.t("git_config.flash.invalid", reason:)
    end
  rescue GitProviders::Error => e
    I18n.t("git_config.flash.fetch_failed", reason: e.message)
  end

  private
    attr_reader :managed_app, :version, :user, :requester

    # Members can't edit deploy.yml in the panel (ManagedAppPolicy#configure?); their way to change
    # it is getting it merged. Any other commit (a feature branch, a fork's pull request head) could
    # carry ERB nobody reviewed, and adopting it runs that on the panel host.
    def restricted? = [ user, requester ].compact.any? { |person| !person.admin? }

    def on_default_branch?(sha)
      client = managed_app.git_client
      client.compare(client.default_branch, sha)[:total].zero?
    end
end

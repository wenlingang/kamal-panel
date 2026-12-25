# Continuous deploy from the panel (ManagedApp#auto_deploy_enabled): when the newest commit of the
# repository's default branch has passed CI and its image is in the registry, deploy it the way a person pressing
# deploy would. CI only builds and pushes; it needs no SSH key and no secrets.
#
# What stays in force: freezes and the pause after a rollback block it (it tries again once they're
# lifted), an app needing a second person gets a waiting request instead of a deploy, and the deploy
# runs through the usual closed path (RepoConfigAdoption, AuditLog.start!, RunActionJob).
#
# It acts on each version at most once (ManagedApp#auto_deploy_version): a deploy that failed, a
# request someone rejected, or a manual rollback to an older version is left alone until the next
# commit. The deploys run as the admin who turned it on; it stops when they're no longer an admin.
class AutoDeploy
  # Commit-versioned apps only: "newest" for tags would need a version order the panel doesn't have.
  SUPPORTED_FORMATS = %w[sha short_sha].freeze
  RETRY_REFUSED_AFTER = 5.minutes

  def self.call(managed_app) = new(managed_app).call

  def initialize(managed_app)
    @managed_app = managed_app
  end

  # => the outcome, also stored on the app for the settings page (auto_deploy_status / _detail).
  def call
    return nil unless managed_app.auto_deploy_enabled? && !managed_app.deactivated?

    status, detail = check
    managed_app.update_columns(auto_deploy_status: status.to_s, auto_deploy_detail: detail&.to_s&.truncate(255),
                               auto_deploy_checked_at: Time.current)
    status
  rescue GitProviders::Error => e
    record(:git_error, e.message)
  rescue Kamal::ConfigParser::ParseError
    record(:config_unparseable)
  rescue Actions::Base::InvalidVersion
    record(:invalid_version)
  end

  private
    attr_reader :managed_app

    def image_status(version) = RegistryProbe.new(managed_app).status(version)

    def record(status, detail = nil)
      managed_app.update_columns(auto_deploy_status: status.to_s, auto_deploy_detail: detail&.truncate(255),
                                 auto_deploy_checked_at: Time.current)
      status
    end

    def check
      actor = managed_app.auto_deploy_by
      return :actor_unavailable unless actor&.admin? && !actor.deactivated?
      return :git_not_configured unless managed_app.git_configured?
      return :unsupported_format unless SUPPORTED_FORMATS.include?(managed_app.version_format)

      client = managed_app.git_client
      # Always the default branch, never the app's git_branch: members may change that one, and the
      # deploy runs as an admin (whose config adoption isn't limited to merged commits).
      commit = client.commits(branch: client.default_branch, limit: 1).first
      return :no_commit if commit.nil?

      version = managed_app.version_for(sha: commit.sha)
      if version == managed_app.auto_deploy_version
        return [ :done, version ] unless refused_run_to_retry?

        release(version)
      end

      # Before CI: a version someone already deployed by hand (and maybe rolled back since) is never
      # deployed again by this.
      if ManagedAppStatus.new(managed_app).sole_running_version == version
        claim(version)
        return [ :already_live, version ]
      end

      case client.ci_status(commit.sha)
      when "success" then nil
      when "failure" then return [ :ci_failed, version ]
      when "none" then return [ :ci_unavailable, version ]
      else return [ :waiting_ci, version ]
      end
      return [ :waiting_image, version ] unless image_status(version) == :present
      if (reason = managed_app.deploy_block_reason)
        return [ :blocked, reason ]
      end
      return [ :busy, version ] if action_in_flight?

      Actions::Deploy.new(managed_app, target_version: version).validate!
      return [ :done, version ] unless claim(version)

      begin
        result = managed_app.require_deploy_approval? ? request_approval(version, actor) : deploy(version, commit.sha, actor)
      rescue StandardError
        release(version)
        raise
      end
      # A refused config (or a Git hiccup reading it) is tried again on the next check.
      release(version) if result.first == :config_refused
      result
    end

    def release(version)
      ManagedApp.where(id: managed_app.id, auto_deploy_version: version)
                .update_all(auto_deploy_version: nil, auto_deploy_audit_log_id: nil)
      managed_app.auto_deploy_version = nil
    end

    # The deploy it started never ran: RunActionJob refused it (deploy lock held, lock state unknown,
    # a freeze or pause begun while it was queued). Tried again, at most every RETRY_REFUSED_AFTER,
    # so a lock that stays unreadable doesn't add an audit row every minute.
    def refused_run_to_retry?
      log = AuditLog.find_by(id: managed_app.auto_deploy_audit_log_id)
      log.present? && log.result == "failure" && log.command == RunActionJob::NOT_RUN &&
        log.finished_at.present? && log.finished_at <= RETRY_REFUSED_AFTER.ago
    end

    # Taken with a conditional update so two overlapping checks act on a version only once.
    def claim(version)
      claimed = ManagedApp.where(id: managed_app.id)
                          .where("auto_deploy_version IS NULL OR auto_deploy_version != ?", version)
                          .update_all(auto_deploy_version: version)
      managed_app.auto_deploy_version = version if claimed.positive?
      claimed.positive?
    end

    # A queued or running action would make this deploy fail on the lock; wait for the next check.
    def action_in_flight?
      AuditLog.where(managed_app:, result: "pending", action_name: Actions::Base.registry.keys)
              .where(created_at: AuditLog::INTERRUPTED_AFTER.ago..).exists?
    end

    # A newer commit replaces the request still waiting for an older one.
    def request_approval(version, actor)
      now = Time.current
      managed_app.deploy_approvals.pending.where(auto_deploy: true)
                 .update_all(status: "rejected", decided_at: now, updated_at: now)
      approval = managed_app.deploy_approvals.create!(user: actor, target_version: version, auto_deploy: true,
                                                      config_digest: managed_app.deploy_config_digest)
      AuditLog.record_access!(user: actor, action_name: "deploy_approval.auto_request", managed_app:,
                              detail: approval.target_version)
      [ :approval_requested, version ]
    end

    def deploy(version, sha, actor)
      if (alert = RepoConfigAdoption.call(managed_app, version, user: actor, ref: sha))
        return [ :config_refused, alert ]
      end

      # Built after the config may have changed: the hosts come from the config being deployed.
      action = Actions::Deploy.new(managed_app, target_version: version)
      log = AuditLog.start!(user: actor, managed_app:, action_name: "deploy", target_version: action.target_version,
                            hosts: action.affected_hosts, config_digest: managed_app.run_config_digest)
      AuditLog.record_access!(user: actor, action_name: "auto_deploy.deploy", managed_app:, detail: version)
      managed_app.update_columns(auto_deploy_audit_log_id: log.id)
      RunActionJob.perform_later(log.id)
      [ :deployed, version ]
    end
end

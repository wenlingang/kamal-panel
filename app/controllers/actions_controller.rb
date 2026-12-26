class ActionsController < ApplicationController
  def create
    app = ManagedApp.find(params[:managed_app_id])
    action_class = Actions::Base.find(params[:name])

    unless ManagedAppPolicy.new(Current.user, app).run?(action_class)
      return redirect_to actions_tab(app), alert: t("flash.no_permission")
    end

    if action_class.confirm_by_name? && params[:confirm_name] != app.name
      return redirect_to actions_tab(app), alert: t("flash.confirm_name_failed")
    end

    # The target (accessory name / host) is checked against the app's parsed config before
    # anything is audited: an audit row for an action aimed at something deploy.yml doesn't declare
    # would record an operation that could never have run.
    if action_class == Actions::Start
      version = Actions::Start.version_for(app)
      return redirect_to actions_tab(app), alert: t("flash.start_version_unknown") unless version
    elsif action_class == Actions::RunAlias
      # The image a one-off command runs in is the one running now, picked here, never by the caller.
      # Stale observations could name a version someone has since replaced outside the panel.
      version = RollbackCandidates.new(app).running_version unless ManagedAppStatus.new(app).stale?
      return redirect_to actions_tab(app), alert: t("aliases.flash.version_unknown") unless version
    else
      version = params[:version].presence
    end
    action = action_class.new(app, target_version: version, target: params[:target].presence)
    action.validate!

    # Guardrails apply to deploying only: rollback stays available as the way out. A protected app's
    # deploy goes through the deploy tab, where it waits for a second person.
    # `app boot --version` with a version that isn't running is a deploy in all but name.
    if action_class == Actions::Deploy || boots_other_version?(action_class, app)
      if (reason = app.deploy_block_reason)
        return redirect_to actions_tab(app), alert: reason
      end
      return redirect_to actions_tab(app), alert: t("flash.deploy_approval.use_deploy_tab") if app.require_deploy_approval?
    end
    # The deploy tab is where the repository's config is adopted; deploying from here would use the stale copy.
    if action_class == Actions::Deploy && app.config_from_git?
      return redirect_to actions_tab(app), alert: t("git_config.flash.use_deploy_tab")
    end

    log = AuditLog.start!(user: Current.user, managed_app: app,
                          action_name: params[:name], target_version: version,
                          target: action.target, hosts: action.affected_hosts,
                          config_digest: (app.run_config_digest if action_class == Actions::Deploy))
    RunActionJob.perform_later(log.id)

    redirect_to managed_app_action_path(app, log)
  rescue Actions::Base::UnknownAction
    redirect_to actions_tab(app), alert: t("flash.unknown_action")
  rescue Actions::Base::InvalidTarget
    redirect_to actions_tab(app), alert: t("flash.invalid_target")
  rescue Actions::Base::InvalidVersion
    redirect_to actions_tab(app), alert: t("flash.invalid_version")
  rescue Kamal::ConfigParser::ParseError
    redirect_to actions_tab(app), alert: t("flash.config_unparseable")
  end

  def show
    @managed_app = ManagedApp.find(params[:managed_app_id])
    # would render another app's execution output under this app's breadcrumb.
    @audit_log = AuditLog.where(managed_app: @managed_app).find(params[:id])

    action_class = Actions::Base.find(@audit_log.action_name)
    unless ManagedAppPolicy.new(Current.user, @managed_app).run?(action_class)
      redirect_to @managed_app, alert: t("flash.no_permission")
    end
  rescue Actions::Base::UnknownAction
    redirect_to @managed_app, alert: t("flash.no_permission")
  end

  private
    # A refused action sends people back to the tab they submitted from, where the form and the
    # flash explaining the refusal sit together.
    def actions_tab(app) = managed_app_path(app, tab: "actions")

    # Only the one version the restart button offers counts as a plain restart: the version running
    # on every host that runs one, by data that isn't stale. ManagedAppStatus#versions also lists
    # versions that only a stopped container still carries, and every version of a drifted app, and
    # booting either of those changes what's live without the freeze, pause or second-person checks
    # a deploy gets. Stale data may predate a deploy made outside the panel, so it proves nothing.
    def boots_other_version?(action_class, app)
      action_class == Actions::Restart &&
        (RollbackCandidates.new(app).running_version != params[:version].presence || ManagedAppStatus.new(app).stale?)
    end
end

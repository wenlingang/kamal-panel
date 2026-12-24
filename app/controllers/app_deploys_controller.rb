# Deploying one app (spec 6): the version list (a frame on the deploy tab), the confirm page and
# the POST. The POST goes through the same closed action set as everything else (Actions::Deploy,
# AuditLog.start!, RunActionJob, which checks the deploy lock before running).
class AppDeploysController < ApplicationController
  before_action :set_managed_app

  # The frame body of the deploy tab. Slow by nature (Git platform + registry), which is why it is
  # a frame and not part of the tab.
  def versions
    @live_versions = ManagedAppStatus.new(@managed_app).versions
    @rows = load_rows if @managed_app.git_configured?

    render layout: false
  end

  # The confirm page itself is the confirmation: no typed name, unlike rollback, because here the
  # person has just picked the version from a list and sees what changes before pressing deploy.
  def new
    @version = params[:version].to_s.strip
    Actions::Deploy.new(@managed_app, target_version: @version).validate!
    # Parse now, inside the rescue below: the page lists roles and hosts, and a parse failure
    # while rendering would surface as a 500 instead of a message.
    @managed_app.parsed_config

    @preview = DeployPreview.new(@managed_app, @version)
    # Promoting from another environment: named on the page so it's clear the image isn't rebuilt.
    @promoted_from = PromotionSources.new(@managed_app).sources.find { |source| source.app.id.to_s == params[:from].to_s && source.version == @version }
  rescue Actions::Base::InvalidVersion
    redirect_to deploy_tab, alert: t("flash.invalid_version")
  rescue Kamal::ConfigParser::ParseError
    redirect_to deploy_tab, alert: t("flash.config_unparseable")
  end

  def create
    version = params[:version].to_s.strip
    Actions::Deploy.new(@managed_app, target_version: version).validate!

    # Freezes and a pause after rollback are checked before anything is audited or changed: a
    # refused deploy never happened.
    if (reason = @managed_app.deploy_block_reason)
      return redirect_to deploy_tab, alert: reason
    end
    # A protected app takes the repository's config when the deploy is approved, not now.
    return request_approval(version) if @managed_app.require_deploy_approval?

    if (alert = RepoConfigAdoption.call(@managed_app, version, user: Current.user))
      return redirect_to deploy_tab, alert:
    end

    # Built after the config may have changed: the hosts come from the config being deployed.
    action = Actions::Deploy.new(@managed_app, target_version: version)

    log = AuditLog.start!(user: Current.user, managed_app: @managed_app, action_name: "deploy",
                          target_version: action.target_version, hosts: action.affected_hosts,
                          config_digest: @managed_app.run_config_digest)
    RunActionJob.perform_later(log.id)

    redirect_to managed_app_action_path(@managed_app, log)
  rescue Actions::Base::InvalidVersion
    redirect_to deploy_tab, alert: t("flash.invalid_version")
  rescue Kamal::ConfigParser::ParseError
    redirect_to deploy_tab, alert: t("flash.config_unparseable")
  end

  private
    # Deploying is act? (spec 9), same as restart. The version list and confirm page use the same
    # check: they spend the Git token's quota and lead nowhere for anyone who can't deploy.
    def set_managed_app
      @managed_app = ManagedApp.find(params[:managed_app_id])
      require_permission!(:act, @managed_app)
    end

    def deploy_tab = managed_app_path(@managed_app, tab: "deploy")

    # A protected app's deploy waits on the deploy tab for someone else to approve it
    # (DeployApprovalsController); nothing runs yet.
    def request_approval(version)
      approval = @managed_app.deploy_approvals.create!(user: Current.user, target_version: version,
                                                       config_digest: @managed_app.deploy_config_digest)
      AuditLog.record_access!(user: Current.user, action_name: "deploy_approval.request", managed_app: @managed_app,
                              detail: approval.target_version)
      redirect_to deploy_tab, notice: t("flash.deploy_approval.requested")
    end

    # A Git platform outage degrades the list to "type a version", it doesn't break the tab.
    def load_rows
      DeployCandidates.new(@managed_app, live_versions: @live_versions).rows
    rescue GitProviders::Error => e
      @git_error = e.message
      nil
    end
end

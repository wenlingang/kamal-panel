# Deploys → freezes: windows when version-changing deploys of an app (or every app) are refused,
# in the panel and, through the pre-deploy hook's gate, from CI. Admin only: a freeze stops
# everyone's releases. destroy ends one now (or cancels one that hasn't started); the row stays.
class DeployFreezesController < ApplicationController
  authorize :manage, on: DeployFreeze, only: %i[ index new create destroy ]

  def index
    @freezes = DeployFreeze.current_or_upcoming.includes(:managed_app, :user).order(:starts_at)
    @past = DeployFreeze.where(ends_at: ..Time.current).includes(:managed_app, :user).order(ends_at: :desc).limit(20)
  end

  def new
    @freeze = DeployFreeze.new(managed_app_id: params[:managed_app_id], starts_at: Time.current)
    @apps = ManagedApp.active.order(:name)
    @duration = 1440
  end

  def create
    @apps = ManagedApp.active.order(:name)
    attributes = params.expect(deploy_freeze: [ :managed_app_id, :reason, :starts_at ])
    @duration = params.dig(:deploy_freeze, :duration).presence&.to_i
    starts_at = Time.zone.parse(attributes[:starts_at].to_s) || Time.current
    starts_at = Time.current if starts_at < Time.current

    @freeze = DeployFreeze.new(managed_app_id: attributes[:managed_app_id].presence, reason: attributes[:reason].to_s.strip.presence,
                               starts_at:, ends_at: (starts_at + @duration.minutes if @duration), user: Current.user)

    if @freeze.save
      AuditLog.record_access!(user: Current.user, action_name: "deploy_freeze.create", managed_app_id: @freeze.managed_app_id,
                              detail: @freeze.reason)
      redirect_to deploy_freezes_path, notice: t("flash.deploy_freeze.added")
    else
      render :new, status: :unprocessable_entity
    end
  end

  def destroy
    freeze = DeployFreeze.find(params[:id])
    freeze.end!
    AuditLog.record_access!(user: Current.user, action_name: "deploy_freeze.end", managed_app_id: freeze.managed_app_id,
                            detail: freeze.reason)
    redirect_to deploy_freezes_path, notice: t("flash.deploy_freeze.ended")
  end
end

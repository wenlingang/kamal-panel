# Config history of one app: what changed in each saved version, and putting an earlier version of
# deploy.yml, the destination file and the hooks back. Seeing it takes what the edit page takes
# (act?); restoring is a config change, admins only (configure?).
class ConfigVersionsController < ApplicationController
  before_action :set_version

  def show
    @comparison = @version.comparison(@version.previous)
  end

  def restore
    require_permission!(:configure, @managed_app)
    return if performed?

    if @version.matches_current?(@managed_app)
      return redirect_to(managed_app_config_version_path(@managed_app, @version.number),
                         notice: t("config_versions.flash.already_current", number: @version.number))
    end

    @managed_app.assign_attributes(ConfigVersion::RESTORABLE.to_h { |field| [ field, @version.public_send(field) ] })
    @managed_app.config_version_source = "restore"
    @managed_app.config_version_restored_from = @version.number
    if @managed_app.save
      if @managed_app.last_poll_error
        @managed_app.update_columns(last_poll_error: nil, last_poll_error_at: nil, first_poll_error_at: nil)
      end
      AuditLog.record_access!(user: Current.user, action_name: "app.config_restore", managed_app: @managed_app,
                              detail_key: "app.config_restored", detail_args: { "number" => @version.number })
      redirect_to managed_app_path(@managed_app, tab: "history", anchor: "config-history"),
                  notice: t("config_versions.flash.restored", number: @version.number)
    else
      redirect_to managed_app_config_version_path(@managed_app, @version.number),
                  alert: t("config_versions.flash.invalid", reason: @managed_app.errors.full_messages.to_sentence)
    end
  end

  private
    def set_version
      @managed_app = ManagedApp.find(params[:managed_app_id])
      require_permission!(:act, @managed_app)
      return if performed?

      @version = @managed_app.config_versions.includes(:user).find_by!(number: params[:id])
    end
end

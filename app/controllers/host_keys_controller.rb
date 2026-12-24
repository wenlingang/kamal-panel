# Forgetting a host key the panel recorded on first connection, after the host was really
# reinstalled (or its key rotated). The next connection records the new key. Admin only: a member
# resetting it could wave a man in the middle through.
class HostKeysController < ApplicationController
  def destroy
    managed_app = ManagedApp.find(params[:managed_app_id])
    require_permission!(:configure, managed_app)
    return if performed?

    host = params[:ssh_host].to_s
    return redirect_to(managed_app_path(managed_app), alert: t("flash.host_key.unknown_host")) unless managed_app.parsed_config.all_hosts.include?(host)

    host_alias = SshHostKey.host_alias(host, managed_app.parsed_config.ssh_options)
    removed = SshHostKey.where(host: host_alias).delete_all
    if removed.positive?
      AuditLog.record_access!(user: Current.user, action_name: "host_key.reset", managed_app:, detail: host)
    end
    redirect_to managed_app_path(managed_app), notice: t("flash.host_key.reset", host:)
  end
end

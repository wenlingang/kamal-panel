# Writes a finished panel deploy's result to the Git platform (GitHub Deployments, GitLab
# deployments) when the app's connection has write_deployments on. A side record: it runs after the
# deploy, and when the platform refuses (token without write access, environment protection) the
# deploy is untouched and only the log says so. Written once per deploy, never retried: a retry
# after a lost answer would record the same deploy twice.
class WriteGitDeploymentJob < ApplicationJob
  # Several round trips to a possibly slow platform: kept off the single-threaded alerts worker.
  queue_as :default

  discard_on ActiveJob::DeserializationError

  # Without a destination Kamal deploys "production"; the destination name is the environment otherwise.
  def self.environment_for(event) = event.destination.presence || "production"

  def perform(deploy_event)
    return unless writable?(deploy_event)

    app = deploy_event.managed_app
    client = app.git_client
    return unless client.supports_deployments?

    sha = client.commit(deploy_event.version).sha
    url = client.create_deployment(
      sha:, ref: app.git_branch.presence || client.default_branch,
      environment: self.class.environment_for(deploy_event), success: deploy_event.result == :success,
      log_url: deploy_event.audit_log && PanelUrl.for(Rails.application.routes.url_helpers.managed_app_action_path(app, deploy_event.audit_log))
    )
    deploy_event.update_column(:git_deployment_url, url)
  rescue GitProviders::Error => e
    Rails.logger.warn("[git deployment] #{app&.name} #{deploy_event.version}: #{e.message}")
  end

  private
    def writable?(event)
      event.panel? && event.result != :running && event.git_deployment_url.nil? &&
        event.managed_app.git_configured? && event.managed_app.git_connection.write_deployments?
    end
end

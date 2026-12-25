# Runs AutoDeploy for every active app that turned it on (config/recurring.yml). One app's failure
# doesn't stop the others; it's recorded on that app.
class AutoDeployAllJob < ApplicationJob
  queue_as :collect

  def perform
    ManagedApp.active.where(auto_deploy_enabled: true).find_each do |app|
      AutoDeploy.call(app)
    rescue StandardError => e
      Rails.logger.error("[auto_deploy] app=#{app.id} #{e.class}: #{e.message}")
      app.update_columns(auto_deploy_status: "error", auto_deploy_detail: e.message.truncate(255),
                         auto_deploy_checked_at: Time.current)
    end
  end
end

# Writing a panel deploy's result back to the Git platform (GitHub Deployments / GitLab
# deployments). Off by default, per connection: it needs a token allowed to write deployments.
class AddGitDeploymentWriteback < ActiveRecord::Migration[8.1]
  def change
    add_column :git_connections, :write_deployments, :boolean, default: false, null: false
    # Where the result went (the platform's deployment page), so it is written once.
    add_column :deploy_events, :git_deployment_url, :string
  end
end

class AddDeployGuardrailsToManagedApps < ActiveRecord::Migration[8.1]
  def change
    # Set by a successful rollback: deploys stay refused until someone resumes them, so the version
    # that was just rolled back isn't redeployed by the next pipeline run.
    add_column :managed_apps, :deploys_paused_at, :datetime
    add_column :managed_apps, :deploys_paused_reason, :string
    add_reference :managed_apps, :deploys_paused_by, foreign_key: { to_table: :users }
    # Protected apps: a panel deploy waits for a second person's approval.
    add_column :managed_apps, :require_deploy_approval, :boolean, null: false, default: false
  end
end

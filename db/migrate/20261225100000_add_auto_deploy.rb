# Deploying the tracked branch's newest commit once its CI passed and its image is in the registry
# (AutoDeploy). Off by default; only an admin turns it on, and that admin is who the deploys run as.
class AddAutoDeploy < ActiveRecord::Migration[8.1]
  def change
    add_column :managed_apps, :auto_deploy_enabled, :boolean, default: false, null: false
    add_reference :managed_apps, :auto_deploy_by, foreign_key: { to_table: :users, on_delete: :nullify }
    # The newest version auto deploy acted on (deployed, requested approval for, or found live): it
    # never acts on the same version twice, so a failed deploy or a manual rollback isn't undone.
    add_column :managed_apps, :auto_deploy_version, :string
    add_column :managed_apps, :auto_deploy_status, :string
    add_column :managed_apps, :auto_deploy_detail, :string
    add_column :managed_apps, :auto_deploy_checked_at, :datetime
    # The deploy it last started: one the run refused (lock held, freeze begun in the queue) is tried again.
    add_column :managed_apps, :auto_deploy_audit_log_id, :integer
    add_column :deploy_approvals, :auto_deploy, :boolean, default: false, null: false
  end
end

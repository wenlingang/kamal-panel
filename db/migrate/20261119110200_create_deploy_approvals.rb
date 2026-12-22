class CreateDeployApprovals < ActiveRecord::Migration[8.1]
  def change
    # A deploy of a protected app, waiting for someone other than the requester to approve it.
    create_table :deploy_approvals do |t|
      t.references :managed_app, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.string :target_version, null: false
      t.string :status, null: false, default: "pending"
      t.references :decided_by, foreign_key: { to_table: :users }
      t.datetime :decided_at
      t.references :audit_log, foreign_key: true
      t.timestamps
    end
  end
end

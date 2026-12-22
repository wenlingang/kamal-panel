class CreateDeployFreezes < ActiveRecord::Migration[8.1]
  def change
    # A stretch of time when version-changing deploys of one app (or every app, managed_app_id nil)
    # are refused: release freezes, holidays, an incident under investigation. Rollback stays open.
    create_table :deploy_freezes do |t|
      t.references :managed_app, foreign_key: true
      t.references :user, foreign_key: true
      t.string :reason
      t.datetime :starts_at, null: false
      t.datetime :ends_at
      t.timestamps
    end
    add_index :deploy_freezes, [ :starts_at, :ends_at ]
  end
end

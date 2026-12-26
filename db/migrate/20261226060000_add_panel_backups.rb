# Backups of the panel's own database (PanelBackup), off until an admin picks a backup destination.
class AddPanelBackups < ActiveRecord::Migration[8.1]
  def change
    add_reference :instance_settings, :panel_backup_destination, foreign_key: { to_table: :backup_destinations }
    add_column :instance_settings, :panel_backup_keep, :integer, null: false, default: 7

    create_table :panel_backups do |t|
      t.references :backup_destination, null: false, foreign_key: true
      t.references :user, foreign_key: true
      t.string :state, null: false
      t.string :object_key
      t.integer :size_bytes
      t.text :error
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.datetime :pruned_at
      t.timestamps
    end
    add_index :panel_backups, :started_at
  end
end

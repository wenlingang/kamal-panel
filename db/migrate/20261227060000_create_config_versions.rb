# Config edited in the panel (deploy.yml, the destination file, hooks, .kamal/secrets) had no
# history: after a bad edit nobody could see what changed or go back. One row per saved change.
# Secrets are kept as names and keyed digests only, never values, so the history cannot leak a
# rotated secret; hooks are encrypted like the column they copy.
class CreateConfigVersions < ActiveRecord::Migration[8.1]
  def change
    create_table :config_versions do |t|
      t.references :managed_app, null: false, foreign_key: true
      t.references :user, foreign_key: true
      t.integer :number, null: false
      t.string :source, null: false, default: "edit"
      t.integer :restored_from_number
      t.text :config_yaml, null: false
      t.string :destination
      t.text :destination_config_yaml
      t.text :kamal_hooks
      t.text :secret_digests
      t.text :changed_fields
      t.datetime :created_at, null: false
    end
    add_index :config_versions, [ :managed_app_id, :number ], unique: true
  end
end

# Host keys the panel saw the first time it connected to each host (trust on first use). Kept in
# the database rather than ~/.ssh/known_hosts: the container's home is not persistent.
class CreateSshHostKeys < ActiveRecord::Migration[8.1]
  def change
    create_table :ssh_host_keys do |t|
      t.string :host, null: false
      t.string :key_type, null: false
      t.text :public_key, null: false
      t.string :fingerprint, null: false
      t.timestamps
    end
    add_index :ssh_host_keys, [ :host, :key_type ], unique: true
  end
end

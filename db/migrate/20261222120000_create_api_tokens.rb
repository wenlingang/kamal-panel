# Personal API tokens for the MCP endpoint (/mcp). Only a SHA256 digest is stored, like the hook
# token; the plain value is shown once when created. The switch lives in instance_settings and is
# off by default: with it off, /mcp answers 404 for everyone.
class CreateApiTokens < ActiveRecord::Migration[8.1]
  def change
    create_table :api_tokens do |t|
      t.references :user, null: false, foreign_key: true
      t.string :name, null: false
      t.string :token_digest, null: false
      t.string :scope, null: false, default: "read"
      t.datetime :expires_at, null: false
      t.datetime :last_used_at
      t.string :last_used_ip
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :api_tokens, :token_digest, unique: true

    add_column :instance_settings, :mcp_enabled, :boolean, null: false, default: false
  end
end

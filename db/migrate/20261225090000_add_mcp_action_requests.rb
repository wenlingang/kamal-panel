# MCP phase two: an MCP client may ask for a deploy or a restart of an app an admin opened for it;
# the request waits as a DeployApproval until a person confirms it in the panel.
class AddMcpActionRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :managed_apps, :mcp_actions_allowed, :boolean, default: false, null: false
    add_column :deploy_approvals, :action_name, :string, default: "deploy", null: false
    add_reference :deploy_approvals, :api_token, foreign_key: { on_delete: :nullify }
    # One waiting MCP request per app, also when two calls race.
    add_index :deploy_approvals, :managed_app_id, unique: true, name: "index_deploy_approvals_one_pending_mcp",
                                                  where: "status = 'pending' AND api_token_id IS NOT NULL"
  end
end

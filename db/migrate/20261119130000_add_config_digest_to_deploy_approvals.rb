class AddConfigDigestToDeployApprovals < ActiveRecord::Migration[8.1]
  def change
    # ManagedApp#deploy_config_digest when the deploy was requested; approving needs it unchanged.
    add_column :deploy_approvals, :config_digest, :string
  end
end

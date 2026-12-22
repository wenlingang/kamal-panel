class AddVerificationToDeployEvents < ActiveRecord::Migration[8.1]
  def change
    add_column :deploy_events, :verification, :string
    add_column :deploy_events, :verification_notes, :text
    add_column :deploy_events, :verified_at, :datetime
  end
end

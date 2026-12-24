# The config a queued deploy was asked to run with (ManagedApp#run_config_digest). RunActionJob
# refuses the deploy when the app's config no longer matches by the time it runs. Nullable: rows
# from before this column, and actions other than deploy, have none and run unchecked as before.
class AddConfigDigestToAuditLogs < ActiveRecord::Migration[8.1]
  def change
    add_column :audit_logs, :config_digest, :string
  end
end

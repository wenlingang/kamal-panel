# Backup storage was S3-only. A destination now has a provider: the panel host's own disk, Aliyun
# OSS, another S3-compatible service, or self-hosted storage (MinIO...). Existing rows are "s3" and
# keep working unchanged; a local one has no endpoint, bucket or keys, so those may be empty now.
class AddProviderToBackupDestinations < ActiveRecord::Migration[8.1]
  def change
    add_column :backup_destinations, :provider, :string, null: false, default: "s3"
    add_column :backup_destinations, :directory, :string
    change_column_null :backup_destinations, :endpoint, true
    change_column_null :backup_destinations, :bucket, true
    change_column_null :backup_destinations, :access_key_id, true
    change_column_null :backup_destinations, :secret_access_key, true
  end
end

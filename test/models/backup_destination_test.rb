require "test_helper"

class BackupDestinationTest < ActiveSupport::TestCase
  test "a local destination needs only a directory, and drops object-storage fields" do
    destination = BackupDestination.create!(name: "disk", provider: "local", directory: " /backups/ ",
                                            endpoint: "https://x", bucket: "b", access_key_id: "k", secret_access_key: "s")

    assert_equal "/backups", destination.directory
    assert_nil destination.endpoint
    assert_nil destination.secret_access_key
    assert_kind_of LocalStorage, destination.storage
    assert_equal "/backups", destination.location
  end

  test "a local destination defaults to the panel's volume and refuses relative or escaping paths" do
    assert_equal BackupDestination.default_directory, BackupDestination.create!(name: "disk", provider: "local").directory
    assert_not BackupDestination.new(name: "a", provider: "local", directory: "backups").valid?
    assert_not BackupDestination.new(name: "b", provider: "local", directory: "/srv/../etc").valid?
  end

  test "Aliyun OSS builds the S3-compatible endpoint from the region, virtual-hosted" do
    destination = BackupDestination.create!(name: "oss", provider: "aliyun_oss", region: "oss-cn-shanghai", bucket: "acme",
                                            path_style: true, access_key_id: "k", secret_access_key: "s")

    assert_equal "cn-shanghai", destination.region
    assert_equal "https://s3.oss-cn-shanghai.aliyuncs.com", destination.endpoint
    assert_not destination.path_style?
    assert_equal "https://acme.s3.oss-cn-shanghai.aliyuncs.com/x", destination.storage.object_uri("x").to_s

    destination.update!(oss_internal: "1")
    assert_equal "https://s3.oss-cn-shanghai-internal.aliyuncs.com", destination.endpoint
    assert BackupDestination.find(destination.id).oss_internal, "the checkbox reads back from the endpoint"
  end

  test "Aliyun OSS needs a known region; object storage needs its keys" do
    assert_not BackupDestination.new(name: "oss", provider: "aliyun_oss", region: "", bucket: "acme",
                                     access_key_id: "k", secret_access_key: "s").valid?
    assert_not BackupDestination.new(name: "minio", provider: "private", endpoint: "http://minio:9000", bucket: "acme").valid?
    assert_not BackupDestination.new(name: "x", provider: "ftp").valid?
  end

  test "existing destinations are S3-compatible ones" do
    destination = BackupDestination.create!(name: "r2", endpoint: "https://acct.r2.cloudflarestorage.com", region: "auto",
                                            bucket: "backups", access_key_id: "k", secret_access_key: "s")

    assert_equal "s3", destination.provider
    assert_kind_of ObjectStorage, destination.storage
  end

  test "the internal-endpoint box counts on create too" do
    destination = BackupDestination.create!(name: "oss", provider: "aliyun_oss", region: "cn-beijing", bucket: "acme",
                                            oss_internal: "1", access_key_id: "k", secret_access_key: "s")

    assert_equal "https://s3.oss-cn-beijing-internal.aliyuncs.com", destination.endpoint
  end

  test "the provider can't change once backups are stored, and leaving OSS for private storage restores path style" do
    destination = BackupDestination.create!(name: "oss", provider: "aliyun_oss", region: "cn-beijing", bucket: "acme",
                                            access_key_id: "k", secret_access_key: "s")
    destination.update!(provider: "private", endpoint: "http://minio:9000")
    assert destination.path_style?

    PanelBackup.create!(backup_destination: destination, state: "succeeded", object_key: "kamal-panel/a.gz", started_at: Time.current)
    assert_not destination.update(provider: "local")
    assert destination.errors.added?(:provider, :in_use)
    assert destination.reload.update(prefix: "renamed"), "other fields stay editable"
  end
end

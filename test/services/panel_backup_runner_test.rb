require "test_helper"

class PanelBackupRunnerTest < ActiveSupport::TestCase
  include HttpStub

  setup do
    @destination = BackupDestination.create!(name: "minio", endpoint: "http://minio.internal:9000", bucket: "backups",
                                             prefix: "panel", access_key_id: "key", secret_access_key: "secret")
    @setting = InstanceSetting.current
    @setting.update!(panel_backup_destination: @destination, panel_backup_keep: 2)
    @dir = Dir.mktmpdir("panel-backup-test")
    @database = File.join(@dir, "source.sqlite3")
    SQLite3::Database.new(@database) do |db|
      db.execute("PRAGMA journal_mode = WAL")
      db.execute("CREATE TABLE users (email TEXT)")
      db.execute("INSERT INTO users VALUES ('admin@example.com')")
    end
  end

  teardown { FileUtils.rm_rf(@dir) }

  test "copies the database, gzips it, uploads it, and keeps only `keep` copies" do
    old = 3.times.map do |i|
      PanelBackup.create!(backup_destination: @destination, state: "succeeded", object_key: "panel/kamal-panel/old-#{i}.sqlite3.gz",
                          started_at: (i + 1).days.ago, finished_at: (i + 1).days.ago)
    end
    uploaded = nil

    stub_http(%r{\APUT http://minio\.internal:9000/backups/panel/kamal-panel/\d{8}T\d{6}Z-\d+\.sqlite3\.gz\z} => ->(request) {
                uploaded = request.body_stream.read
                [ 200, "" ]
              },
              %r{\ADELETE http://minio\.internal:9000/backups/panel/kamal-panel/old-} => [ 204, "" ]) do |calls|
      backup = PanelBackupRunner.call(@setting, database: @database)

      assert_predicate backup, :succeeded?, backup.error
      assert_equal uploaded.bytesize, backup.size_bytes
      assert_equal 2, calls.count { |call| call[:key].start_with?("DELETE") }, "keep 2: the new one and the newest old one"
    end

    restored = File.join(@dir, "restored.sqlite3")
    File.binwrite(restored, Zlib.gunzip(uploaded))
    SQLite3::Database.new(restored) do |db|
      assert_equal [ [ "admin@example.com" ] ], db.execute("SELECT email FROM users")
    end
    assert_nil old[0].reload.pruned_at
    assert old[1].reload.pruned_at && old[2].reload.pruned_at
  end

  test "copies the panel's own database by default" do
    assert File.exist?(PanelBackupRunner.database_path), "points at the configured primary database file"

    stub_http(%r{\APUT } => [ 200, "" ]) do
      assert_predicate PanelBackupRunner.call(@setting), :succeeded?
    end
  end

  test "a failed upload is recorded with its error" do
    stub_http(%r{\APUT } => [ 403, "<Error><Code>AccessDenied</Code><Message>no</Message></Error>" ]) do
      backup = PanelBackupRunner.call(@setting, database: @database)

      assert_predicate backup, :failed?
      assert_includes backup.error, "AccessDenied"
    end
  end

  test "a database that can't be opened fails the run instead of raising" do
    backup = PanelBackupRunner.call(@setting, database: File.join(@dir, "missing.sqlite3"))

    assert_predicate backup, :failed?
    assert_match "SQLite3", backup.error
  end

  test "does nothing when no destination is picked" do
    @setting.update!(panel_backup_destination: nil)

    assert_nil PanelBackupRunner.call(@setting, database: @database)
    assert_empty PanelBackup.all
  end

  test "the job marks a copy cut off by a restart as failed" do
    stale = PanelBackup.create!(backup_destination: @destination, state: "running", started_at: 2.hours.ago)
    @setting.update!(panel_backup_destination: nil)

    PanelBackupJob.perform_now

    assert_predicate stale.reload, :failed?
    assert_equal I18n.t("panel_backups.runner.interrupted"), stale.error
  end

  test "a destination picked for panel backups can't be deleted" do
    assert_not @destination.destroy
    assert BackupDestination.exists?(@destination.id)
  end

  test "a local destination keeps the copies on the panel host" do
    target = File.join(@dir, "backups")
    local = BackupDestination.create!(name: "disk", provider: "local", directory: target)
    @setting.update!(panel_backup_destination: local, panel_backup_keep: 1)

    first = PanelBackupRunner.call(@setting, database: @database, now: 1.minute.ago)
    second = PanelBackupRunner.call(@setting, database: @database)

    assert_predicate second, :succeeded?, second.error
    path = local.storage.path_for(second.object_key)
    assert path.start_with?("#{target}/kamal-panel/")
    Zlib::GzipReader.open(path) { |gzip| assert gzip.read.start_with?("SQLite format 3") }
    assert first.reload.pruned_at, "keep 1 removes the older copy"
    assert_not File.exist?(File.join(target, first.object_key))
  end
end

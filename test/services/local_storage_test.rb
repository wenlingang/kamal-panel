require "test_helper"

class LocalStorageTest < ActiveSupport::TestCase
  setup do
    @dir = Dir.mktmpdir("local-storage-test")
    @destination = BackupDestination.create!(name: "disk", provider: "local", directory: @dir, prefix: "nightly")
    @storage = @destination.storage
  end

  teardown { FileUtils.rm_rf(@dir) }

  test "puts, finds and deletes a file under the directory" do
    @storage.put("nightly/app/db/a.sql.gz", StringIO.new("dump"), size: 4)

    path = @storage.path_for("nightly/app/db/a.sql.gz")
    assert_equal File.join(@dir, "nightly/app/db/a.sql.gz"), path
    assert_equal "dump", File.read(path)
    assert_equal 0o600, File.stat(path).mode & 0o777
    assert_empty Dir.glob(File.join(@dir, "**/*.part-*"))

    @storage.delete("nightly/app/db/a.sql.gz")
    assert_not File.exist?(path)
    @storage.delete("nightly/app/db/a.sql.gz") # already gone is fine
    assert_raises(ObjectStorage::Error) { @storage.path_for("nightly/app/db/a.sql.gz") }
  end

  test "a short write is an error and leaves nothing behind" do
    assert_raises(ObjectStorage::Error) { @storage.put("nightly/b.gz", StringIO.new("abc"), size: 10) }
    assert_empty Dir.glob(File.join(@dir, "**/*")).select { |path| File.file?(path) }
  end

  test "keys can't leave the directory" do
    assert_raises(ObjectStorage::Error) { @storage.put("../escape", StringIO.new("x"), size: 1) }
    assert_raises(ObjectStorage::Error) { @storage.path_for("/etc/passwd") }
    @storage.put("~backups/a", StringIO.new("x"), size: 1) # a literal folder name, not a home directory
    assert File.file?(File.join(@dir, "~backups/a"))
  end

  test "check writes and removes a marker, and reports an unwritable directory" do
    assert_nil @destination.check!

    @destination.update!(directory: File.join(@dir, "file"))
    File.write(File.join(@dir, "file"), "not a directory")
    assert_match(/directory|exists/i, @destination.check!)
  end
end

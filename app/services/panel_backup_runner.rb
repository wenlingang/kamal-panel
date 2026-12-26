require "zlib"

# One copy of the panel's own database, start to finish: a consistent snapshot of the SQLite file
# (VACUUM INTO, from its own read-only connection so it never waits on or joins a transaction of the
# caller), gzipped into a temp file, uploaded to the chosen backup destination, then the copies past
# `keep` removed.
#
# Only the primary database: the queue, cache and cable databases hold nothing that can't be rebuilt.
# The copy carries secrets, SSH keys and passwords encrypted with the Active Record encryption keys,
# which are NOT in it: a copy plus its bucket keys can't read them, and restoring needs the original
# keys (environment variables, or storage/panel_secrets.yml on an install that generated them).
class PanelBackupRunner
  def self.call(...) = new(...).call

  # database: path of the SQLite file to copy (the primary database by default; tests pass their own).
  def initialize(setting = InstanceSetting.current, user: nil, now: Time.current, database: nil)
    @setting = setting
    @user = user
    @now = now
    @database = database || self.class.database_path
  end

  def self.database_path
    File.expand_path(ActiveRecord::Base.connection_db_config.database, Rails.root)
  end

  # Returns the PanelBackup, finished either way; nil when no destination is set.
  def call
    destination = setting.panel_backup_destination
    return nil if destination.nil?

    backup = PanelBackup.create!(backup_destination: destination, user:, state: "running", started_at: now)

    Dir.mktmpdir("panel-backup") do |dir|
      snapshot = File.join(dir, "panel.sqlite3")
      copy_database(snapshot)
      gzipped = "#{snapshot}.gz"
      Zlib::GzipWriter.open(gzipped) { |gzip| File.open(snapshot, "rb") { |io| IO.copy_stream(io, gzip) } }

      key = destination.key_for("kamal-panel/#{now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{backup.id}.sqlite3.gz")
      size = File.size(gzipped)
      File.open(gzipped, "rb") do |io|
        destination.storage.put(key, io, size:, sha256: Digest::SHA256.file(gzipped).hexdigest, content_type: "application/gzip")
      end
      backup.update!(state: "succeeded", object_key: key, size_bytes: size, finished_at: Time.current)
    end

    prune(destination)
    backup
  rescue ObjectStorage::Error, SQLite3::Exception, Errno::ENOSPC => e
    fail!(backup, "#{e.class}: #{e.message}")
  rescue StandardError => e
    # A bug to see in the job's error report, but the row must not sit at "running". A copy already
    # uploaded stays a success when only the pruning after it broke.
    fail!(backup, "#{e.class}: #{e.message}") if backup&.running?
    raise
  end

  private
    attr_reader :setting, :user, :now, :database

    def copy_database(target)
      db = SQLite3::Database.new(database, readonly: true)
      db.busy_timeout = 15_000
      db.execute("VACUUM INTO ?", [ target ])
      raise SQLite3::Exception, "empty snapshot" unless File.size?(target)
    ensure
      db&.close
    end

    def fail!(backup, message)
      return nil if backup.nil?

      backup.update!(state: "failed", error: message.to_s.truncate(4000), finished_at: Time.current)
      backup
    end

    # Keeps the newest `keep` copies on this destination that still exist; removes the objects of the
    # rest. A delete that fails is tried again after the next backup (the row stays unpruned).
    def prune(destination)
      destination.panel_backups.downloadable.order(started_at: :desc, id: :desc).offset(setting.panel_backup_keep).each do |old|
        destination.storage.delete(old.object_key)
        old.update!(pruned_at: Time.current)
      rescue ObjectStorage::Error => e
        Rails.logger.warn("[panel_backup] could not remove #{old.object_key}: #{e.message}")
      end
    end
end

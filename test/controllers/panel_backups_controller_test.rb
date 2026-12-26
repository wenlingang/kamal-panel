require "test_helper"

class PanelBackupsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @destination = BackupDestination.create!(name: "r2", endpoint: "https://acct.r2.cloudflarestorage.com", region: "auto",
                                             bucket: "backups", access_key_id: "key", secret_access_key: "secret")
  end

  def sign_in(role)
    User.create!(email_address: "#{role}@example.com", password: "secret123456", role:)
    post session_path, params: { email_address: "#{role}@example.com", password: "secret123456" }
  end

  test "admin turns panel backups on and off, audited" do
    sign_in("admin")

    patch panel_backup_settings_path, params: { instance_setting: { panel_backup_destination_id: @destination.id, panel_backup_keep: 14 } }

    assert_redirected_to backup_destinations_path
    assert_equal @destination, InstanceSetting.current.panel_backup_destination
    assert_equal 14, InstanceSetting.current.panel_backup_keep
    assert_equal "panel_backup.configure", AuditLog.last.action_name

    patch panel_backup_settings_path, params: { instance_setting: { panel_backup_destination_id: "", panel_backup_keep: 14 } }
    assert_not InstanceSetting.current.reload.panel_backup_enabled?
  end

  test "an out-of-range keep is refused" do
    sign_in("admin")

    patch panel_backup_settings_path, params: { instance_setting: { panel_backup_destination_id: @destination.id, panel_backup_keep: 0 } }

    assert_redirected_to backup_destinations_path
    assert flash[:alert].present?
    assert_not InstanceSetting.current.reload.panel_backup_enabled?
  end

  test "back up now queues a job only when it is on" do
    sign_in("admin")

    assert_no_enqueued_jobs(only: PanelBackupJob) { post panel_backups_path }
    assert_equal I18n.t("panel_backups.create.not_enabled"), flash[:alert]

    InstanceSetting.current.update!(panel_backup_destination: @destination)
    assert_enqueued_jobs(1, only: PanelBackupJob) { post panel_backups_path }
    assert_equal "panel_backup.run", AuditLog.last.action_name

    PanelBackup.create!(backup_destination: @destination, state: "running", started_at: Time.current)
    assert_no_enqueued_jobs(only: PanelBackupJob) { post panel_backups_path }
    assert_equal I18n.t("panel_backups.create.already_running"), flash[:alert]

    # One cut off by a restart doesn't block: the job marks it failed and starts a new copy.
    PanelBackup.update_all(started_at: 2.hours.ago)
    assert_enqueued_jobs(1, only: PanelBackupJob) { post panel_backups_path }
  end

  test "download redirects to a short-lived signed link, audited" do
    sign_in("admin")
    backup = PanelBackup.create!(backup_destination: @destination, state: "succeeded", object_key: "kamal-panel/x.sqlite3.gz",
                                 started_at: 1.hour.ago, finished_at: 1.hour.ago)

    get download_panel_backup_path(backup)

    assert_response :redirect
    assert_match %r{\Ahttps://acct\.r2\.cloudflarestorage\.com/backups/kamal-panel/x\.sqlite3\.gz\?.*X-Amz-Expires=300}, response.location
    assert_equal "panel_backup.download", AuditLog.last.action_name
  end

  test "the settings page shows the section, and members can't reach any of it" do
    sign_in("admin")
    get backup_destinations_path
    assert_response :success
    assert_select "#panel-backup select[name='instance_setting[panel_backup_destination_id]']"

    delete session_path
    sign_in("developer")
    InstanceSetting.current.update!(panel_backup_destination: @destination)
    post panel_backups_path
    assert_redirected_to root_path
    patch panel_backup_settings_path, params: { instance_setting: { panel_backup_destination_id: "" } }
    assert_redirected_to root_path
    assert InstanceSetting.current.reload.panel_backup_enabled?
  end

  test "a backup on the panel host's disk is sent by the panel itself" do
    sign_in("admin")
    dir = Dir.mktmpdir("panel-download")
    local = BackupDestination.create!(name: "disk", provider: "local", directory: dir)
    local.storage.put("kamal-panel/x.sqlite3.gz", StringIO.new("gz"), size: 2)
    backup = PanelBackup.create!(backup_destination: local, state: "succeeded", object_key: "kamal-panel/x.sqlite3.gz",
                                 started_at: 1.hour.ago, finished_at: 1.hour.ago)

    get download_panel_backup_path(backup)
    assert_response :success
    assert_equal "gz", response.body
    assert_match(/attachment; filename="x\.sqlite3\.gz"/, response.headers["Content-Disposition"])

    File.delete(File.join(dir, "kamal-panel/x.sqlite3.gz"))
    get download_panel_backup_path(backup)
    assert_redirected_to backup_destinations_path
    assert_equal I18n.t("flash.backup_run.gone"), flash[:alert]
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end

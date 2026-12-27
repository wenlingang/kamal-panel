require "test_helper"

class ActionsControllerTest < ActionDispatch::IntegrationTest
  # Note: the variable can't be named @app -- ActionDispatch::IntegrationTest itself reserves the
  # @app instance variable for the Rack app under test (ActionDispatch::Integration::Runner#app).
  # Assigning @app in setup overrides it, so integration_session treats this ManagedApp as the Rack
  # app and every route helper (e.g. session_path) stops working.
  setup do
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read,
                              destination: "production")
  end

  def sign_in(role)
    User.create!(email_address: "#{role}@example.com", password: "secret123456", role: role)
    post session_path, params: { email_address: "#{role}@example.com", password: "secret123456" }
  end

  def observe_running(version, observed_at: Time.current)
    Observation.create!(managed_app: @managed_app, host: "127.0.0.1", role: "web",
                        container_name: "blog-web-production-#{version}", version:,
                        docker_status: "running", reachable: true, observed_at:)
  end

  test "rejects an unknown action name without writing an audit entry" do
    sign_in("admin")
    assert_no_difference("AuditLog.count") do
      post managed_app_actions_path(@managed_app), params: { name: "exec" }
    end
  end

  test "admin triggering restart records a pending audit entry" do
    observe_running("v1")
    sign_in("admin")
    assert_difference("AuditLog.count", 1) do
      post managed_app_actions_path(@managed_app), params: { name: "restart", version: "v1" }
    end
    assert_equal [ "pending", "v1" ], [ AuditLog.last.result, AuditLog.last.target_version ]
  end

  # `app boot` without --version can't run in the panel (no git checkout to derive one from); the
  # request used to be audited and queued only to fail in the job.
  test "a restart without a version is refused before anything is audited" do
    sign_in("admin")
    assert_no_difference("AuditLog.count") do
      post managed_app_actions_path(@managed_app), params: { name: "restart" }
    end
    assert_equal I18n.t("flash.invalid_version"), flash[:alert]
  end

  # `kamal app start --version V` starts the container of version V; the old placeholder version
  # started nothing, so start after stop never worked.
  test "start starts the version the last deploy made live, whatever version the request names" do
    @managed_app.deploy_events.create!(version: "v1", source: "panel", succeeded_at: 2.hours.ago, created_at: 2.hours.ago)
    @managed_app.deploy_events.create!(version: "v2", source: "hook", succeeded_at: 1.hour.ago, created_at: 1.hour.ago,
                                       observed_at: 1.hour.ago)
    @managed_app.deploy_events.create!(version: "v3", source: "panel", failed_at: 10.minutes.ago, created_at: 10.minutes.ago)
    # A hook report the panel never saw running is only a claim made with the app's report token.
    @managed_app.deploy_events.create!(version: "v0", source: "hook", succeeded_at: 5.minutes.ago, created_at: 5.minutes.ago)
    sign_in("admin")

    assert_difference("AuditLog.count", 1) do
      post managed_app_actions_path(@managed_app), params: { name: "start", version: "v1" }
    end
    assert_equal "v2", AuditLog.last.target_version
    assert_equal [ "app", "start", "--version", "v2" ],
                 Actions::Start.new(@managed_app, target_version: AuditLog.last.target_version).cli_args
  end

  test "start prefers the version a host still runs over the deploy history, unless that data is stale" do
    @managed_app.deploy_events.create!(version: "v1", source: "panel", succeeded_at: 1.hour.ago)
    observe_running("v2", observed_at: 2.days.ago)
    assert_equal "v1", Actions::Start.version_for(@managed_app)

    observe_running("v2")
    assert_equal "v2", Actions::Start.version_for(@managed_app)
  end

  test "start falls back to the version the panel saw converge when the app predates the panel" do
    @managed_app.update_column(:last_converged_version, "v7")
    Observation.create!(managed_app: @managed_app, host: "127.0.0.1", role: "web",
                        container_name: "blog-web-production-v7", version: "v7",
                        docker_status: "exited", reachable: true, observed_at: Time.current)

    assert_equal "v7", Actions::Start.version_for(@managed_app)
  end

  test "start with no running host and no deploy on record says why instead of starting nothing" do
    sign_in("admin")
    assert_no_difference("AuditLog.count") do
      post managed_app_actions_path(@managed_app), params: { name: "start" }
    end
    assert_equal I18n.t("flash.start_version_unknown"), flash[:alert]
  end

  test "developer cannot trigger actions on someone else's app" do
    sign_in_as users(:three)

    post managed_app_actions_path(@managed_app), params: { name: "start" }

    assert_redirected_to managed_app_path(@managed_app, tab: "actions")
    assert_equal "没有权限执行该操作", flash[:alert]
    assert_equal 0, AuditLog.where(managed_app: @managed_app).count,
      "A rejected action must never leave an audit record; it would show operations that never happened in the audit log"
  end

  # The title says "any", so actually run through every registered write action -- testing only
  # start means that if someone later adds a bypass for one action, this test still won't go red.
  # Note that confirm_by_name? is true for stop / rollback: they aren't even given a confirmation
  # name, yet must still be rejected as "no permission" -- the permission check comes before the
  # confirmation check, and this order is itself pinned by this case (the reverse would tell someone
  # with no right to act that "you mistyped the name").
  test "ops cannot trigger any action that mutates production state" do
    sign_in_as users(:one)

    %w[ start restart stop rollback force_unlock maintenance live accessory_restart accessory_reboot
        proxy_restart proxy_reboot server_bootstrap prune run_alias ].each do |name|
      post managed_app_actions_path(@managed_app), params: { name: }

      assert_redirected_to managed_app_path(@managed_app, tab: "actions")
      assert_equal "没有权限执行该操作", flash[:alert], "#{name} should be rejected as unauthorized"
      assert_equal 0, AuditLog.where(managed_app: @managed_app).count,
        "rejected #{name} must not leave any audit record"
    end
  end

  # The execution page renders the action's full output. ops can run logs site-wide, so as soon as
  # it has run once, this URL exists; show previously had no authorization check, so any logged-in
  # user could read all 200 lines of service logs. Design 11 §3.1 makes only the app name, version
  # and machine address visible to developers across teams; log contents are not part of that
  # trade-off.
  def logs_entry(app = @managed_app, output: "绝密日志一行")
    AuditLog.create!(user: users(:one), managed_app: app, action_name: "logs",
                     hosts: [ "10.0.0.1" ], result: "success", output_digest: output)
  end

  def accessory_app
    ManagedApp.create!(name: "shop", config_yaml: file_fixture("accessory_deploy.yml").read,
                       destination: "production")
  end

  # Rebooting the shared kamal-proxy or installing Docker as root reaches every app on the host, so
  # being a member of this app isn't enough -- not even with the name typed in.
  test "a member of the app cannot reboot the proxy or bootstrap the hosts" do
    developer = users(:three)
    AppMembership.create!(user: developer, managed_app: @managed_app)
    sign_in_as developer

    %w[ proxy_reboot server_bootstrap ].each do |name|
      assert_no_difference("AuditLog.count") do
        post managed_app_actions_path(@managed_app), params: { name:, confirm_name: @managed_app.name }
      end
      assert_redirected_to managed_app_path(@managed_app, tab: "actions")
      assert_equal "没有权限执行该操作", flash[:alert], "#{name} should be admin-only"
    end
  end

  test "admin proxy reboot needs the app name typed, then goes through the common audited path" do
    sign_in("admin")

    assert_no_difference("AuditLog.count") do
      post managed_app_actions_path(@managed_app), params: { name: "proxy_reboot", confirm_name: "wrong" }
    end
    assert_equal I18n.t("flash.confirm_name_failed"), flash[:alert]

    assert_difference("AuditLog.count", 1) do
      post managed_app_actions_path(@managed_app), params: { name: "proxy_reboot", confirm_name: @managed_app.name }
    end
    assert_equal [ "proxy_reboot", "pending" ], [ AuditLog.last.action_name, AuditLog.last.result ]
    assert_redirected_to managed_app_action_path(@managed_app, AuditLog.last)
  end

  test "admin server bootstrap is audited against every host of the app" do
    sign_in("admin")

    assert_difference("AuditLog.count", 1) do
      post managed_app_actions_path(@managed_app), params: { name: "server_bootstrap" }
    end
    assert_equal "server_bootstrap", AuditLog.last.action_name
    assert_equal @managed_app.parsed_config.all_hosts, AuditLog.last.hosts
  end

  test "a failed run's page says what most likely went wrong, with the command to copy" do
    sign_in("admin")
    log = AuditLog.start!(user: User.last, managed_app: @managed_app, action_name: "deploy", target_version: "abc", hosts: [])
    log.finish!(result: "failure", command: "kamal deploy", output_digest: "Deploy lock found", duration_ms: 5,
                diagnosis: FailureDiagnosis.call("Deploy lock found"))

    get managed_app_action_path(@managed_app, log)

    assert_response :success
    assert_select ".run-diagnosis", text: /#{Regexp.escape(I18n.t("failure_diagnosis.deploy_lock.cause"))}/
    assert_select ".run-diagnosis-command code", text: "kamal lock status"
  end

  def alias_app
    ManagedApp.create!(name: "shop", config_yaml: file_fixture("alias_deploy.yml").read, destination: "production")
  end

  def observe_alias_app(app, version)
    %w[ 10.0.0.1 10.0.0.2 ].each do |host|
      Observation.create!(managed_app: app, host:, role: "web",
                          container_name: "blog-web-production-#{version}", version:,
                          docker_status: "running", reachable: true, observed_at: Time.current)
    end
  end

  # Members get the one-off commands an admin wrote; the version is the running one, whatever was sent.
  test "an app member runs an alias in the running version, audited with its hosts" do
    app = alias_app
    observe_alias_app(app, "v7")
    developer = users(:three)
    AppMembership.create!(user: developer, managed_app: app)
    sign_in_as developer

    assert_difference("AuditLog.count", 1) do
      post managed_app_actions_path(app), params: { name: "run_alias", target: "migrate", version: "evil" }
    end
    log = AuditLog.last
    assert_equal [ "run_alias", "migrate", "v7", "pending" ], [ log.action_name, log.target, log.target_version, log.result ]
    assert_equal %w[ 10.0.0.1 10.0.0.2 ], log.hosts
    assert_redirected_to managed_app_action_path(app, log)
  end

  test "an alias the panel won't run is refused without an audit entry" do
    app = alias_app
    observe_alias_app(app, "v7")
    sign_in("admin")

    %w[ console ship rem ghost nope ].each do |target|
      assert_no_difference("AuditLog.count") do
        post managed_app_actions_path(app), params: { name: "run_alias", target: }
      end
      assert_equal I18n.t("flash.invalid_target"), flash[:alert], target
    end
  end

  test "an alias can't run before the panel knows the running version" do
    app = alias_app
    sign_in("admin")

    assert_no_difference("AuditLog.count") do
      post managed_app_actions_path(app), params: { name: "run_alias", target: "migrate" }
    end
    assert_equal I18n.t("aliases.flash.version_unknown"), flash[:alert]
  end

  test "an alias can't run on stale observations of the running version" do
    app = alias_app
    observe_alias_app(app, "v7")
    Observation.where(managed_app: app).update_all(observed_at: 2.days.ago)
    sign_in("admin")

    assert ManagedAppStatus.new(app).stale?
    assert_no_difference("AuditLog.count") do
      post managed_app_actions_path(app), params: { name: "run_alias", target: "migrate" }
    end
    assert_equal I18n.t("aliases.flash.version_unknown"), flash[:alert]
  end
end

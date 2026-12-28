require "test_helper"

# The pause after rollback, without a fake host: the CLI run and the lock read are stubbed.
class RunActionJobGuardrailsTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "op@example.com", password: "secret123456", role: "admin")
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production")
  end

  def with_cli(status, output: "done")
    run = KamalCli::Invocation.instance_method(:run)
    lock = KamalLock.instance_method(:status)
    KamalCli::Invocation.define_method(:run) { |*_args, &_block| { status:, output: } }
    KamalLock.define_method(:status) { { locked: false } }
    yield
  ensure
    KamalCli::Invocation.define_method(:run, run)
    KamalLock.define_method(:status, lock)
  end

  def run_action(name, status: 0, **cli)
    log = AuditLog.start!(user: @user, managed_app: @managed_app, action_name: name, target_version: "abc123", hosts: [])
    with_cli(status, **cli) { RunActionJob.new.perform(log.id) }
    log.reload
  end

  test "a successful rollback pauses deploys of the app" do
    log = run_action("rollback")

    assert_equal "success", log.result
    @managed_app.reload
    assert @managed_app.deploys_paused?
    assert_equal @user, @managed_app.deploys_paused_by
    assert_match "abc123", @managed_app.deploys_paused_reason
  end

  test "a failed rollback, or a successful deploy, doesn't pause" do
    run_action("rollback", status: 1)
    assert_not @managed_app.reload.deploys_paused?

    run_action("deploy")
    assert_not @managed_app.reload.deploys_paused?
  end

  # Kamal prints that the version has no container left and exits 0.
  test "a rollback Kamal declined is a failure and doesn't pause deploys" do
    log = run_action("rollback", output: "The app version 'abc123' is not available as a container (use 'kamal app containers' for available versions)")

    assert_equal "failure", log.result
    assert_equal "rollback_unavailable", log.diagnosis["key"]
    assert_not @managed_app.reload.deploys_paused?
    assert_equal :failure, @managed_app.deploy_events.last.result
  end

  def queue_deploy
    AuditLog.start!(user: @user, managed_app: @managed_app, action_name: "deploy", target_version: "abc123", hosts: [],
                    config_digest: @managed_app.run_config_digest)
  end

  test "a deploy runs with the config it was queued with" do
    log = queue_deploy
    with_cli(0) { RunActionJob.new.perform(log.id) }

    assert_equal "success", log.reload.result
  end

  test "a deploy whose config changed while it was queued is refused, not run with the new one" do
    log = queue_deploy
    # Another deploy adopting its own version's config, or an admin's edit, in between.
    @managed_app.update!(config_yaml: file_fixture("simple_deploy.yml").read.sub("service: blog", "service: blog # changed"))

    ran = false
    run = KamalCli::Invocation.instance_method(:run)
    KamalCli::Invocation.define_method(:run) { |*_args, &_block| ran = true; { status: 0, output: "" } }
    RunActionJob.new.perform(log.id)

    assert_not ran
    log.reload
    assert_equal "failure", log.result
    assert_match I18n.t("guardrails.blocked.config_changed_in_queue", locale: I18n.default_locale), log.output_digest
  ensure
    KamalCli::Invocation.define_method(:run, run) if run
  end

  test "secrets and hooks count too, and rows without a digest run as before" do
    log = queue_deploy
    @managed_app.update!(kamal_secrets: "TOKEN=changed")
    with_cli(0) { RunActionJob.new.perform(log.id) }
    assert_equal "failure", log.reload.result

    old = AuditLog.start!(user: @user, managed_app: @managed_app, action_name: "deploy", target_version: "abc123", hosts: [])
    with_cli(0) { RunActionJob.new.perform(old.id) }
    assert_equal "success", old.reload.result
  end

  test "the config digest is keyed, not a bare hash of the secrets" do
    @managed_app.update!(kamal_secrets: "TOKEN=weak")
    parts = [ @managed_app.destination, @managed_app.kamal_hooks, @managed_app.kamal_secrets, false, nil, nil, @managed_app.config_path,
              @managed_app.config_yaml, @managed_app.destination_config_yaml ]

    assert_not_equal Digest::SHA256.hexdigest(parts.map(&:to_s).to_json), @managed_app.deploy_config_digest
    assert_match(/\A\h{64}\z/, @managed_app.deploy_config_digest)
  end
end

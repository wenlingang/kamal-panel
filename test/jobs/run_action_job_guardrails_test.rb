require "test_helper"

# The pause after rollback, without a fake host: the CLI run and the lock read are stubbed.
class RunActionJobGuardrailsTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "op@example.com", password: "secret123456", role: "admin")
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production")
  end

  def with_cli(status)
    run = KamalCli::Invocation.instance_method(:run)
    lock = KamalLock.instance_method(:status)
    KamalCli::Invocation.define_method(:run) { |*_args, &_block| { status:, output: "done" } }
    KamalLock.define_method(:status) { { locked: false } }
    yield
  ensure
    KamalCli::Invocation.define_method(:run, run)
    KamalLock.define_method(:status, lock)
  end

  def run_action(name, status: 0)
    log = AuditLog.start!(user: @user, managed_app: @managed_app, action_name: name, target_version: "abc123", hosts: [])
    with_cli(status) { RunActionJob.new.perform(log.id) }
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
end

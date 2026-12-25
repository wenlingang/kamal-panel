require "test_helper"

# RunActionJob's hand-off to post-deploy verification, with the CLI and the lock read stubbed
# (no fake host needed: what's under test is what happens after the command's exit status).
class RunActionJobVerificationTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  FakeInvocation = Struct.new(:status) do
    def run(_args) = { status:, output: "" }
  end

  FakeLock = Struct.new(:unused) do
    def status = { locked: false }
  end

  setup do
    Rails.cache.clear
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production")
    @user = User.create!(email_address: "op@example.com", password: "secret123456", role: "admin")
  end

  def run_deploy(status)
    log = AuditLog.start!(user: @user, managed_app: @app, action_name: "deploy", target_version: "new0001", hosts: [])
    with_stubbed_method(KamalCli::Invocation, :new, ->(*) { FakeInvocation.new(status) }) do
      with_stubbed_method(KamalLock, :new, ->(*) { FakeLock.new }) do
        RunActionJob.new.perform(log.id)
      end
    end
    DeployEvent.find_by!(audit_log: log)
  end

  test "a successful deploy is watched and its verdict scheduled" do
    event = nil
    assert_enqueued_jobs(1, only: VerifyDeployJob) { event = run_deploy(0) }

    assert_equal "watching", event.verification
    assert_predicate event.succeeded_at, :present?
  end

  test "a failed deploy is not watched" do
    event = nil
    assert_no_enqueued_jobs(only: VerifyDeployJob) { event = run_deploy(1) }

    assert_nil event.verification
    assert_predicate event, :failed?
  end

  test "a finished deploy queues the Git write-back only when the connection has it on" do
    assert_no_enqueued_jobs(only: WriteGitDeploymentJob) { run_deploy(0) }

    connection = GitConnection.create!(name: "github", provider: "github", token: "ghp_token_1234", write_deployments: true)
    @app.update!(git_connection: connection, repository: "acme/blog")
    assert_enqueued_jobs(1, only: WriteGitDeploymentJob) { run_deploy(1) }
  end

  private
    def with_stubbed_method(receiver, method_name, replacement)
      original = receiver.method(method_name)
      receiver.define_singleton_method(method_name, &replacement)
      yield
    ensure
      receiver.define_singleton_method(method_name, original)
    end
end

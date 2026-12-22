require "test_helper"

class DeployVerificationTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Rails.cache.clear
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production")
    @start = Time.current.change(usec: 0)
  end

  def deploy(version, at:, verification: "watching")
    DeployEvent.create!(managed_app: @app, version:, source: "panel", started_at: at - 1.minute, succeeded_at: at,
                        verification:, created_at: at - 1.minute)
  end

  def observe(at, version:, health: "healthy", docker_status: "running")
    %w[web worker].each do |role|
      Observation.create!(managed_app: @app, host: "127.0.0.1", role:, reachable: true, version:, docker_status:,
                          container_name: "blog-#{role}-production-#{version}",
                          health: (role == "web" ? health : nil), observed_at: at)
    end
  end

  def verify(event) = DeployVerification.call(event, now: @start + 10.minutes)

  test "a release running everywhere with nothing firing is healthy" do
    event = deploy("new0001", at: @start)
    observe(@start + 5.minutes, version: "new0001")
    observe(@start + 9.minutes, version: "new0001")

    verify(event)

    assert_equal "healthy", event.reload.verification
    assert_empty event.verification_reasons
    assert_equal @start + 10.minutes, event.verified_at
  end

  test "an unhealthy container, a restart in the window and a fired alert make it suspicious, with reasons" do
    deploy("old0001", at: @start - 1.day, verification: "healthy")
    event = deploy("new0001", at: @start)
    observe(@start + 3.minutes, version: "new0001", docker_status: "restarting")
    observe(@start + 9.minutes, version: "new0001", health: "unhealthy")
    rule = AlertRule.create!(name: "日志报错", condition: "unhealthy", for_minutes: 0)
    AlertEvent.create!(alert_rule: rule, managed_app: @app, state: "firing", message_key: "unhealthy",
                       started_at: @start + 4.minutes, fired_at: @start + 4.minutes)

    verify(event)

    event.reload
    assert_predicate event, :suspicious?
    reasons = event.verification_reasons(locale: :en)
    assert reasons.any? { |reason| reason.include?("health check") }, reasons.inspect
    assert reasons.any? { |reason| reason.include?("restarting") }, reasons.inspect
    assert reasons.any? { |reason| reason.include?("日志报错") }, reasons.inspect
    assert_equal "old0001", event.rollback_version
  end

  test "a host still running the old version is suspicious" do
    event = deploy("new0001", at: @start)
    observe(@start + 9.minutes, version: "old0001")

    verify(event)

    assert_predicate event.reload, :suspicious?
    assert_match "old0001", event.verification_reasons(locale: :en).join
  end

  test "a jump in app container CPU against the window before is suspicious" do
    event = deploy("new0001", at: @start)
    observe(@start + 9.minutes, version: "new0001")
    4.times do |i|
      ContainerMetric.create!(managed_app: @app, host: "127.0.0.1", container_name: "blog-web-production-old",
                              source: "web", kind: "app", cpu_percent: 5, mem_bytes: 100.megabytes,
                              sampled_at: @start - 5.minutes + i.minutes)
      ContainerMetric.create!(managed_app: @app, host: "127.0.0.1", container_name: "blog-web-production-new0001",
                              source: "web", kind: "app", cpu_percent: 80, mem_bytes: 110.megabytes,
                              sampled_at: @start + 2.minutes + i.minutes)
    end

    verify(event)

    assert_predicate event.reload, :suspicious?
    assert_equal [ "cpu_jump" ], event.verification_notes.map { |note| note["key"] }
  end

  test "a deploy replaced by a newer one within its window is superseded, not judged" do
    event = deploy("new0001", at: @start)
    deploy("new0002", at: @start + 5.minutes)

    verify(event)

    assert_equal "superseded", event.reload.verification
  end

  test "watch! marks the deploy watching, supersedes an older watch and schedules the verdict" do
    older = deploy("new0001", at: @start - 3.minutes)
    event = DeployEvent.create!(managed_app: @app, version: "new0002", source: "panel", succeeded_at: @start)

    assert_enqueued_with(job: VerifyDeployJob, args: [ event ]) { DeployVerification.watch!(event) }

    assert_equal "watching", event.reload.verification
    assert_equal "superseded", older.reload.verification
  end

  test "the window comes from DEPLOY_VERIFY_MINUTES, falling back to the default" do
    assert_equal 10.minutes, DeployVerification.window(env: {})
    assert_equal 3.minutes, DeployVerification.window(env: { "DEPLOY_VERIFY_MINUTES" => "3" })
    assert_equal 10.minutes, DeployVerification.window(env: { "DEPLOY_VERIFY_MINUTES" => "soon" })
  end
end

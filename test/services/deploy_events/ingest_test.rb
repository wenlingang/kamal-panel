require "test_helper"

class DeployEvents::IngestTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read,
                              destination: "production")
  end

  def ingest(phase, version: "aaaaaaa", performer: "ci", command: "deploy",
             recorded_at: Time.current)
    DeployEvents::Ingest.call(
      managed_app: @app, phase: phase,
      attributes: { version: version, performer: performer, command: command,
                    recorded_at: recorded_at }
    )
  end

  test "post-deploy completes the same attempt instead of creating a new row" do
    started = ingest("started")[:event]
    result = ingest("succeeded")

    assert_equal started.id, result[:event].id
    assert result[:changed]
    assert_predicate result[:event].succeeded_at, :present?
    assert_equal 1, DeployEvent.count
  end

  test "a reported success starts the post-deploy watch" do
    ingest("started")
    assert_enqueued_jobs 1, only: VerifyDeployJob do
      ingest("succeeded")
    end

    assert_equal "watching", DeployEvent.sole.verification
  end

  test "a started report alone is not watched" do
    assert_no_enqueued_jobs(only: VerifyDeployJob) { ingest("started") }
    assert_nil DeployEvent.sole.verification
  end

  test "a rollback reported from CI pauses deploys, like one from the panel" do
    ingest("started", version: "bbbbbbb", command: "rollback")
    ingest("succeeded", version: "bbbbbbb", command: "rollback")

    @app.reload
    assert @app.deploys_paused?
    assert_nil @app.deploys_paused_by
    assert_match "bbbbbbb", @app.deploys_paused_reason
  end

  test "a rollback whose pre-deploy report was lost still pauses; a deploy doesn't" do
    ingest("succeeded", command: "deploy")
    assert_not @app.reload.deploys_paused?

    ingest("succeeded", version: "ccccccc", command: "rollback")
    assert @app.reload.deploys_paused?
  end
end

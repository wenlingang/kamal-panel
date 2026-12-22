require "test_helper"

class DeployFreezeTest < ActiveSupport::TestCase
  setup do
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production")
    @other = ManagedApp.create!(name: "shop", config_yaml: file_fixture("simple_deploy.yml").read, destination: "production")
  end

  test "an app's freeze covers that app, a global one covers every app, and only while it runs" do
    now = Time.current
    DeployFreeze.create!(managed_app: @app, starts_at: now - 1.minute, ends_at: now + 1.hour, reason: "release week")

    assert DeployFreeze.active_for(@app, now)
    assert_nil DeployFreeze.active_for(@other, now)
    assert_nil DeployFreeze.active_for(@app, now + 2.hours)

    DeployFreeze.create!(starts_at: now + 1.day)
    assert_nil DeployFreeze.active_for(@other, now), "a planned freeze hasn't started"
    assert DeployFreeze.active_for(@other, now + 2.days), "a global freeze without an end covers every app"
  end

  test "ending a freeze keeps the row and lifts it" do
    freeze = DeployFreeze.create!(managed_app: @app, starts_at: 1.minute.ago)
    freeze.end!

    assert_not freeze.reload.active?
    assert_nil DeployFreeze.active_for(@app)
  end

  test "ending a freeze that hasn't started yet cancels it" do
    freeze = DeployFreeze.create!(managed_app: @app, starts_at: 1.day.from_now, reason: "next week")

    freeze.end!

    assert_not DeployFreeze.exists?(freeze.id)
  end

  test "an end before the start is invalid" do
    freeze = DeployFreeze.new(starts_at: Time.current, ends_at: 1.hour.ago)
    assert_not freeze.valid?
  end

  test "the app says why deploys are refused: frozen, then paused, else nothing" do
    assert_nil @app.deploy_block_reason

    @app.pause_deploys!(user: nil, reason: "rolled back")
    assert_match "rolled back", @app.deploy_block_reason(locale: :en)
    assert_match "paused", @app.deploy_block_reason(locale: :en)

    DeployFreeze.create!(starts_at: 1.minute.ago, reason: "holiday")
    assert_match "holiday", @app.deploy_block_reason(locale: :en)
    assert_match "frozen", @app.deploy_block_reason(locale: :en)

    DeployFreeze.update_all(ends_at: Time.current)
    @app.resume_deploys!
    assert_nil @app.reload.deploy_block_reason
  end
end

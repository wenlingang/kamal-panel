require "test_helper"

# Hosts that answer differently in one round: each keeps its own row, none costs the others theirs.
class Collectors::MixedHostsTest < ActiveSupport::TestCase
  setup do
    @app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("accessory_deploy.yml").read, destination: "production")
  end

  def with_results(results)
    session = Object.new
    session.define_singleton_method(:capture_many) { |_hosts| results }
    original = Collectors::SshSession.method(:new)
    Collectors::SshSession.define_singleton_method(:new) { |*| session }
    yield
  ensure
    Collectors::SshSession.define_singleton_method(:new, original)
  end

  def result(host, stdout: nil, error: nil) = [ host, Collectors::SshSession::Result.new(host:, stdout:, error:) ]

  test "an unreachable host is recorded next to one that answered" do
    container = { name: "blog-web-production-abc1234", state: "running", status: "Up 1 hour", role: "web", destination: "production" }
    with_results([ result("10.0.0.1", stdout: container.to_json), result("10.0.0.2", error: "timeout") ].to_h) do
      Collectors::ContainerCollector.call(@app)
    end

    assert_equal [ [ "10.0.0.1", true, "abc1234" ], [ "10.0.0.2", false, nil ] ],
                 Observation.latest_for(@app).order(:host).pluck(:host, :reachable, :version)
    assert_equal [ "10.0.0.2" ], ManagedAppStatus.new(@app).unreachable_hosts
  end

  test "old, new and unreachable kamal-proxies in one round" do
    routes = { "blog-web-production" => { "targets" => [ "791f079fc67b:80" ], "state" => "running" } }.to_json
    with_results([ result("10.0.0.1", stdout: "panel-container=0123456789ab \npanel-container=791f079fc67b blog-web-production-abc1234\n#{routes}\n"),
                   result("10.0.0.2", stdout: "Error: unknown flag: --json\n"),
                   result("10.0.0.3", error: "timeout") ].to_h) do
      Collectors::ProxyCollector.call(@app)
    end

    assert_equal [ "blog-web-production-abc1234:80", nil, nil ],
                 ProxyTarget.latest_for(@app).order(:host).pluck(:target)
    assert_match(/unknown flag/, ProxyTarget.find_by(host: "10.0.0.2").raw)
  end
end

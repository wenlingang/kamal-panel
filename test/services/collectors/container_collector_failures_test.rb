require "test_helper"

# What the collector stores when docker ps didn't list containers; no real host needed.
class Collectors::ContainerCollectorFailuresTest < ActiveSupport::TestCase
  setup do
    @app = ManagedApp.create!(name: "blog", destination: "production",
                              config_yaml: file_fixture("two_host_deploy.yml").read)
  end

  # Both hosts answer `stdout` (SshSession merges stderr into it).
  def observe(stdout)
    collector = Collectors::ContainerCollector.new(@app)
    result = Collectors::SshSession::Result.new(host: nil, stdout:, error: nil)
    collector.define_singleton_method(:results) { managed_app.app_hosts.index_with { result } }
    collector.call
    Observation.latest_for(@app).first
  end

  test "docker refusing to answer is stored with its reason, not as unreadable output" do
    {
      "bash: line 1: docker: command not found\n" => "docker_missing",
      "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock\n" => "docker_permission",
      "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?\n" => "docker_daemon_down"
    }.each do |stdout, problem|
      Observation.delete_all
      observation = observe(stdout)

      refute observation.reachable
      assert_equal problem, Collectors::ContainerCollector.docker_problem_in(observation.error)
      assert_includes observation.error, stdout.strip
      assert_equal "docker_unavailable", ManagedAppStatus.new(@app).badge_key
      assert_equal "docker_unavailable", StatusHistory.new(@app).recorded_cells.last.badge_key
      %i[en zh-CN].each { |locale| assert I18n.exists?("managed_apps.host_table.docker_problems.#{problem}", locale) }
    end
  end

  test "a warning next to real containers is skipped, unknown output stays unparseable" do
    line = { name: "blog-web-production-abc", state: "running", status: "Up 1 minute", role: "web", destination: "production" }.to_json
    assert observe("Cannot connect to the Docker daemon\n#{line}\n").reachable

    Observation.delete_all
    observe("something else \xC4\xE3 entirely\n")
    assert_equal "unparseable", ManagedAppStatus.new(@app).badge_key
  end
end

require "test_helper"

class WriteGitDeploymentJobTest < ActiveSupport::TestCase
  SHA = ("c" * 40).freeze
  GITHUB = "https://api.github.com/repos/acme/blog".freeze
  GITLAB = "https://gitlab.com/api/v4/projects/group%2Fblog".freeze

  setup do
    Rails.cache.clear
    @previous_url = Rails.application.config.x.panel_url
    Rails.application.config.x.panel_url = "https://panel.example.com"
    @user = User.create!(email_address: "op@example.com", password: "secret123456", role: "admin")
  end

  teardown { Rails.application.config.x.panel_url = @previous_url }

  def app_on(provider, repository, write: true, branch: "main")
    connection = GitConnection.create!(name: provider, provider:, token: "token_#{provider}_1234", write_deployments: write)
    ManagedApp.create!(name: "blog-#{provider}", config_yaml: file_fixture("simple_deploy.yml").read, destination: "staging",
                       git_connection: connection, repository:, git_branch: branch)
  end

  def finished_event(app, success: true)
    log = AuditLog.start!(user: @user, managed_app: app, action_name: "deploy", target_version: "ccccccc", hosts: [])
    app.deploy_events.create!(source: "panel", version: "ccccccc", destination: app.destination, started_at: 1.minute.ago,
                              audit_log: log, **(success ? { succeeded_at: Time.current } : { failed_at: Time.current }))
  end

  def github_commit = [ 200, { sha: SHA, commit: { message: "x", author: { name: "Dev" }, committer: {} } } ]

  test "github: records the deployment and its final status, once" do
    event = finished_event(app_on("github", "acme/blog"))
    routes = { "GET #{GITHUB}/commits/ccccccc" => github_commit,
               "POST #{GITHUB}/deployments" => [ 201, { id: 77 } ],
               "POST #{GITHUB}/deployments/77/statuses" => [ 201, { id: 1 } ] }

    stub_http(routes) do |calls|
      WriteGitDeploymentJob.perform_now(event)
      WriteGitDeploymentJob.perform_now(event.reload)

      assert_equal 3, calls.size
      deployment = JSON.parse(calls.second[:body])
      assert_equal({ "ref" => SHA, "environment" => "staging", "auto_merge" => false, "required_contexts" => [] },
                   deployment.slice("ref", "environment", "auto_merge", "required_contexts"))
      status = JSON.parse(calls.third[:body])
      assert_equal "success", status["state"]
      assert_equal "https://panel.example.com/apps/#{event.managed_app_id}/actions/#{event.audit_log_id}", status["log_url"]
    end
    assert_equal "https://github.com/acme/blog/deployments/staging", event.reload.git_deployment_url
  end

  test "gitlab: one call with the failed status and the tracked branch" do
    event = finished_event(app_on("gitlab", "group/blog", branch: "release"), success: false)
    routes = { "GET #{GITLAB}/repository/commits/ccccccc" => [ 200, { id: SHA, title: "x", message: "x" } ],
               "POST #{GITLAB}/deployments" => [ 201, { id: 5, environment: { id: 9 } } ] }

    stub_http(routes) do |calls|
      WriteGitDeploymentJob.perform_now(event)

      body = JSON.parse(calls.last[:body])
      assert_equal({ "environment" => "staging", "sha" => SHA, "ref" => "release", "tag" => false, "status" => "failed" }, body)
    end
    assert_equal "https://gitlab.com/group/blog/-/environments/9", event.reload.git_deployment_url
  end

  test "a refusal from the platform is only logged" do
    event = finished_event(app_on("github", "acme/blog"))
    routes = { "GET #{GITHUB}/commits/ccccccc" => github_commit, "POST #{GITHUB}/deployments" => [ 403, {} ] }

    stub_http(routes) { WriteGitDeploymentJob.perform_now(event) }
    assert_nil event.reload.git_deployment_url
  end

  test "nothing is written when the connection has it off, the deploy is still running, or the provider is gitee" do
    off = finished_event(app_on("github", "acme/blog", write: false))
    running = finished_event(app_on("gitlab", "group/blog"))
    running.update!(succeeded_at: nil)
    gitee = finished_event(app_on("gitee", "acme/blog"))

    stub_http({}) do |calls|
      [ off, running, gitee ].each { |event| WriteGitDeploymentJob.perform_now(event) }
      assert_empty calls
    end
  end
end

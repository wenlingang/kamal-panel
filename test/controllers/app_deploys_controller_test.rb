require "test_helper"

class AppDeploysControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  API = "https://api.github.com/repos/acme/blog".freeze
  REGISTRY = "https://registry.example.com/v2/example/blog/manifests".freeze
  LIVE = ("a" * 40).freeze
  NEW = ("b" * 40).freeze
  BROKEN = ("c" * 40).freeze

  setup do
    Rails.cache.clear
    @connection = GitConnection.create!(name: "github", provider: "github", token: "ghp_token_for_tests")
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read,
                                      destination: "production", git_connection: @connection,
                                      repository: "acme/blog",
                                      ssh_credential: Credential.create!(kind: "ssh_key", name: "key",
                                                                         value: FakeHost.private_key))
    Observation.create!(managed_app: @managed_app, host: "127.0.0.1", role: "web", version: LIVE,
                        container_name: "blog-web-production-#{LIVE}", docker_status: "running",
                        reachable: true, observed_at: Time.current)
  end

  def commit_json(sha, title)
    { sha: sha, html_url: "https://github.com/acme/blog/commit/#{sha}",
      commit: { message: title, author: { name: "Dev", date: "2026-11-01T10:00:00Z" },
                committer: { date: "2026-11-01T10:00:00Z" } },
      author: { login: "dev", avatar_url: "https://avatars.example/dev.png" } }
  end

  def ci_routes(sha, conclusion)
    { "GET #{API}/commits/#{sha}/status" => [ 200, { statuses: [] } ],
      "GET #{API}/commits/#{sha}/check-runs?per_page=100" =>
        [ 200, { check_runs: [ { status: "completed", conclusion: conclusion } ] } ] }
  end

  def version_list_routes
    {
      "GET #{API}" => [ 200, { default_branch: "main" } ],
      "GET #{API}/commits?per_page=#{DeployCandidates::LIMIT}&sha=main" =>
        [ 200, [ commit_json(BROKEN, "Broken build"), commit_json(NEW, "Add search"), commit_json(LIVE, "Fix cart") ] ],
      "HEAD #{REGISTRY}/#{BROKEN}" => [ 404 ],
      "HEAD #{REGISTRY}/#{NEW}" => [ 200 ],
      "HEAD #{REGISTRY}/#{LIVE}" => [ 200 ]
    }.merge(ci_routes(BROKEN, "failure"), ci_routes(NEW, "success"), ci_routes(LIVE, "success"))
  end

  test "ops and non-member developers can't see versions, the confirm page, or deploy" do
    [ users(:one), users(:three) ].each do |user|
      sign_in_as user

      get versions_managed_app_deploy_path(@managed_app)
      assert_redirected_to root_path
      get new_managed_app_deploy_path(@managed_app, version: NEW)
      assert_redirected_to root_path

      assert_no_difference -> { AuditLog.count } do
        assert_no_enqueued_jobs(only: RunActionJob) do
          post managed_app_deploy_path(@managed_app), params: { version: NEW }
        end
      end
    end
  end

  test "confirming writes the audit row first, queues the run and opens its output page" do
    sign_in_as users(:two)

    assert_enqueued_with(job: RunActionJob) do
      post managed_app_deploy_path(@managed_app), params: { version: NEW }
    end

    log = AuditLog.last
    assert_equal [ "deploy", NEW, "pending" ], [ log.action_name, log.target_version, log.result ]
    assert_equal [ "127.0.0.1" ], log.hosts
    assert_redirected_to managed_app_action_path(@managed_app, log)
  end

  test "the confirm page names the environment a promoted version comes from" do
    staging = ManagedApp.create!(name: "blog-staging", config_yaml: @managed_app.config_yaml, destination: "staging",
                                 ssh_credential: @managed_app.ssh_credential)
    %w[web worker].each do |role|
      Observation.create!(managed_app: staging, host: "127.0.0.1", role:, reachable: true, version: "abc1234",
                          docker_status: "running", container_name: "blog-#{role}-staging-abc1234",
                          health: (role == "web" ? "healthy" : nil), observed_at: Time.current)
    end
    sign_in_as users(:two)

    get managed_app_path(@managed_app, tab: "deploy")
    assert_select ".promotion a[href=?]", new_managed_app_deploy_path(@managed_app, version: "abc1234", from: staging.id)

    get new_managed_app_deploy_path(@managed_app, version: "abc1234", from: staging.id)
    assert_select ".promotion-note", text: /blog-staging/
  end

  # ---- deploy.yml following Git ---------------------------------------------------------------

  CONTENTS = "https://api.github.com/repos/acme/blog/contents/config".freeze

  def contents(text) = [ 200, { content: Base64.encode64(text) } ]

  def repo_config = @managed_app.config_yaml.sub("cmd: bin/jobs", "cmd: bin/jobs --verbose")

  test "with config from Git on, the repository's config at the version is saved and audited before the deploy" do
    @managed_app.update!(config_from_git: true)
    sign_in_as users(:two)

    stub_http("GET #{CONTENTS}/deploy.yml?ref=#{NEW}" => contents(repo_config),
              "GET #{CONTENTS}/deploy.production.yml?ref=#{NEW}" => [ 404 ]) do
      assert_enqueued_with(job: RunActionJob) do
        post managed_app_deploy_path(@managed_app), params: { version: NEW }
      end
    end

    assert_includes @managed_app.reload.config_yaml, "bin/jobs --verbose"
    applied = AuditLog.where(action_name: "app.update").last
    assert_equal "app.config_from_git", applied.detail_key
    assert_equal NEW, applied.detail_args["version"]
    assert_equal "deploy", AuditLog.last.action_name
  end

  test "with config from Git on, a protected app takes the repository's config when approved, not when requested" do
    @managed_app.update!(config_from_git: true, require_deploy_approval: true)
    developer = users(:three)
    @managed_app.members << developer
    sign_in_as developer

    stub_http({}) do |calls|
      post managed_app_deploy_path(@managed_app), params: { version: NEW }
      assert_empty calls
    end
    assert_not_includes @managed_app.reload.config_yaml, "bin/jobs --verbose"

    sign_out
    sign_in_as users(:two)
    # The request came from a member, so the config must be on the default branch.
    stub_http("GET #{CONTENTS}/deploy.yml?ref=#{NEW}" => contents(repo_config),
              "GET #{CONTENTS}/deploy.production.yml?ref=#{NEW}" => [ 404 ],
              "GET #{API}" => [ 200, { default_branch: "main" } ],
              "GET #{API}/commits/#{NEW}" => [ 200, commit_json(NEW, "Change config") ],
              "GET #{API}/compare/main...#{NEW}" => [ 200, { commits: [], total_commits: 0, behind_by: 0 } ]) do
      assert_enqueued_with(job: RunActionJob) do
        post approve_managed_app_deploy_approval_path(@managed_app, DeployApproval.sole)
      end
    end
    assert_includes @managed_app.reload.config_yaml, "bin/jobs --verbose"
    assert_equal "approved", DeployApproval.sole.status
  end

  test "with config from Git on, a member's deploy only adopts a changed config that is on the default branch" do
    @managed_app.update!(config_from_git: true)
    stored = @managed_app.config_yaml
    developer = users(:three)
    @managed_app.members << developer
    sign_in_as developer
    config_routes = { "GET #{CONTENTS}/deploy.yml?ref=#{NEW}" => contents(repo_config),
                      "GET #{CONTENTS}/deploy.production.yml?ref=#{NEW}" => [ 404 ],
                      "GET #{API}" => [ 200, { default_branch: "main" } ],
                      "GET #{API}/commits/#{NEW}" => [ 200, commit_json(NEW, "Change config") ] }

    stub_http(config_routes.merge("GET #{API}/compare/main...#{NEW}" => [ 200, { commits: [], total_commits: 2, behind_by: 0 } ])) do
      assert_no_enqueued_jobs(only: RunActionJob) do
        post managed_app_deploy_path(@managed_app), params: { version: NEW }
      end
    end
    assert_equal I18n.t("git_config.flash.not_on_default_branch"), flash[:alert]
    assert_equal stored, @managed_app.reload.config_yaml

    Rails.cache.clear
    stub_http(config_routes.merge("GET #{API}/compare/main...#{NEW}" => [ 200, { commits: [], total_commits: 0, behind_by: 3 } ])) do
      assert_enqueued_with(job: RunActionJob) do
        post managed_app_deploy_path(@managed_app), params: { version: NEW }
      end
    end
    assert_includes @managed_app.reload.config_yaml, "bin/jobs --verbose"
  end

  test "with config from Git on, an admin approving a member's request still needs the config on the default branch" do
    @managed_app.update!(config_from_git: true, require_deploy_approval: true)
    stored = @managed_app.config_yaml
    developer = users(:three)
    @managed_app.members << developer
    sign_in_as developer
    post managed_app_deploy_path(@managed_app), params: { version: NEW }

    sign_out
    sign_in_as users(:two)
    stub_http("GET #{CONTENTS}/deploy.yml?ref=#{NEW}" => contents(repo_config),
              "GET #{CONTENTS}/deploy.production.yml?ref=#{NEW}" => [ 404 ],
              "GET #{API}" => [ 200, { default_branch: "main" } ],
              "GET #{API}/commits/#{NEW}" => [ 200, commit_json(NEW, "Change config") ],
              "GET #{API}/compare/main...#{NEW}" => [ 200, { commits: [], total_commits: 1, behind_by: 0 } ]) do
      assert_no_enqueued_jobs(only: RunActionJob) do
        post approve_managed_app_deploy_approval_path(@managed_app, DeployApproval.sole)
      end
    end
    assert_equal I18n.t("git_config.flash.not_on_default_branch"), flash[:alert]
    assert_equal stored, @managed_app.reload.config_yaml
    assert_equal "pending", DeployApproval.sole.status
  end

  test "with config from Git on, a fetch failure or a missing file refuses the deploy" do
    @managed_app.update!(config_from_git: true)
    stored = @managed_app.config_yaml
    sign_in_as users(:two)

    [ [ 500 ], [ 404 ] ].each do |answer|
      Rails.cache.clear
      stub_http("GET #{CONTENTS}/deploy.yml?ref=#{NEW}" => answer,
                "GET #{CONTENTS}/deploy.production.yml?ref=#{NEW}" => [ 404 ]) do
        assert_no_difference -> { AuditLog.count } do
          assert_no_enqueued_jobs(only: RunActionJob) do
            post managed_app_deploy_path(@managed_app), params: { version: NEW }
          end
        end
      end
      assert_redirected_to managed_app_path(@managed_app, tab: "deploy")
      assert flash[:alert].present?
    end
    assert_equal stored, @managed_app.reload.config_yaml
  end

  test "with config from Git on but the Git connection gone, the deploy is refused" do
    @managed_app.update_columns(config_from_git: true, git_connection_id: nil)
    sign_in_as users(:two)

    assert_no_enqueued_jobs(only: RunActionJob) do
      post managed_app_deploy_path(@managed_app), params: { version: NEW }
    end
    assert_equal I18n.t("git_config.flash.not_configured"), flash[:alert]
  end

  test "with config from Git on, a repository config that doesn't parse refuses the deploy" do
    @managed_app.update!(config_from_git: true)
    stored = @managed_app.config_yaml
    sign_in_as users(:two)

    stub_http("GET #{CONTENTS}/deploy.yml?ref=#{NEW}" => contents("service: [unclosed\n"),
              "GET #{CONTENTS}/deploy.production.yml?ref=#{NEW}" => [ 404 ]) do
      assert_no_enqueued_jobs(only: RunActionJob) do
        post managed_app_deploy_path(@managed_app), params: { version: NEW }
      end
    end
    assert_redirected_to managed_app_path(@managed_app, tab: "deploy")
    assert_equal stored, @managed_app.reload.config_yaml
  end

  test "with config from Git off, the deploy never reads the repository's config" do
    sign_in_as users(:two)
    stub_http({}) do |calls|
      assert_enqueued_with(job: RunActionJob) { post managed_app_deploy_path(@managed_app), params: { version: NEW } }
      assert_empty calls
    end
  end

  test "the confirm page shows the config diff against the repository at the target version" do
    @managed_app.update!(config_from_git: true)
    sign_in_as users(:two)

    routes = {
      "GET #{API}/commits/#{NEW}" => [ 200, commit_json(NEW, "Add search") ],
      "GET #{API}/compare/#{LIVE}...#{NEW}" => [ 200, { commits: [], total_commits: 0, behind_by: 0 } ],
      "HEAD #{REGISTRY}/#{NEW}" => [ 200 ],
      "GET #{CONTENTS}/deploy.yml?ref=#{NEW}" => contents(repo_config),
      "GET #{CONTENTS}/deploy.production.yml?ref=#{NEW}" => [ 404 ]
    }.merge(ci_routes(NEW, "success"))
    stub_http(routes) do
      get new_managed_app_deploy_path(@managed_app, version: NEW)
    end

    assert_response :success
    assert_select ".config-diff .diff-add", text: /bin\/jobs --verbose/
    assert_select ".config-from-git-note"
  end

  test "the confirm page lists the pull requests the deploy brings in" do
    sign_in_as users(:two)
    merge = commit_json("m1", "Merge pull request #42 from dev/search").deep_merge(
      commit: { message: "Merge pull request #42 from dev/search\n\nAdd <b>search</b>" })
    routes = {
      "GET #{API}/commits/#{NEW}" => [ 200, commit_json(NEW, "Add search") ],
      "GET #{API}/compare/#{LIVE}...#{NEW}" =>
        [ 200, { commits: [ commit_json("s1", "Fix typo (#40)"), merge ], total_commits: 2, behind_by: 0 } ],
      "HEAD #{REGISTRY}/#{NEW}" => [ 200 ],
      "GET #{CONTENTS}/deploy.yml?ref=#{NEW}" => [ 404 ],
      "GET #{CONTENTS}/deploy.production.yml?ref=#{NEW}" => [ 404 ]
    }.merge(ci_routes(NEW, "success"))
    stub_http(routes) do
      get new_managed_app_deploy_path(@managed_app, version: NEW)
    end

    assert_response :success
    assert_select ".change-requests h2", text: I18n.t("app_deploys.new.change_requests", count: 2)
    assert_select ".change-requests a[href='https://github.com/acme/blog/pull/42']", text: "Add <b>search</b>"
    assert_select ".change-requests a[href='https://github.com/acme/blog/pull/40']", text: "Fix typo"
  end
end

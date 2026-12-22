require "test_helper"

class GitConfigDiffTest < ActiveSupport::TestCase
  API = "https://api.github.com/repos/acme/blog/contents/config".freeze

  setup do
    Rails.cache.clear
    connection = GitConnection.create!(name: "github", provider: "github", token: "ghp_token_for_tests")
    @stored = file_fixture("simple_deploy.yml").read
    @app = ManagedApp.create!(name: "blog", config_yaml: @stored, destination: "production",
                              git_connection: connection, repository: "acme/blog")
  end

  def contents(text) = [ 200, { content: Base64.encode64(text) } ]

  test "unified diff marks removed and added lines with context" do
    old_text = (1..10).map { |n| "line #{n}" }.join("\n")
    new_text = old_text.sub("line 5", "line five").sub("line 10", "line 10\nline 11")

    lines = GitConfigDiff.unified(old_text, new_text)
    assert_equal "@@", lines.first
    assert_includes lines, "-line 5"
    assert_includes lines, "+line five"
    assert_includes lines, "+line 11"
    assert_includes lines, " line 2"
    assert_not_includes lines, " line 1"
    assert_empty GitConfigDiff.unified("a\r\nb\n", "a\nb")
  end

  test "reports per-file status at the ref" do
    changed = @stored.sub(/^service: .*$/, "service: renamed <%= `id` %>")
    stub_http("GET #{API}/deploy.yml?ref=v2" => contents(changed),
              "GET #{API}/deploy.production.yml?ref=v2" => [ 404 ]) do
      diff = GitConfigDiff.new(@app, "v2")
      assert_nil diff.error
      assert_equal [ [ "config/deploy.yml", :changed ], [ "config/deploy.production.yml", :same ] ],
                   diff.files.map { |file| [ file.path, file.status ] }
      assert_includes diff.files.first.lines, "+service: renamed <%= `id` %>"
      assert diff.changed?
      assert_not diff.missing?
    end
  end

  test "a file the repository lacks is missing_in_repo" do
    @app.update!(destination_config_yaml: "servers:\n  web:\n    - 127.0.0.1\n")
    stub_http("GET #{API}/deploy.yml?ref=v2" => contents(@stored),
              "GET #{API}/deploy.production.yml?ref=v2" => [ 404 ]) do
      diff = GitConfigDiff.new(@app, "v2")
      assert_equal %i[same missing_in_repo], diff.files.map(&:status)
      assert diff.missing?
    end
  end

  test "a Git platform failure becomes an error state" do
    stub_http("GET #{API}/deploy.yml?ref=v2" => [ 500 ]) do
      diff = GitConfigDiff.new(@app, "v2")
      assert_nil diff.files
      assert_equal :http_status, diff.error.key
      assert_not diff.changed?
    end
  end

  test "apps without a repository have nothing to compare" do
    @app.update!(git_connection: nil, repository: nil)
    diff = GitConfigDiff.new(@app, "v2")
    assert_nil diff.files
    assert_nil diff.error
  end

  test "the destination file sits next to config_path" do
    @app.config_path = "deploy/kamal.yaml"
    assert_equal "deploy/kamal.production.yaml", @app.destination_config_path
    @app.config_path = "deploy.yml"
    assert_equal "deploy.production.yml", @app.destination_config_path
    @app.config_path = "../etc/deploy.yml"
    assert_not @app.valid?
  end
end

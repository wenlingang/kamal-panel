require "test_helper"

class GitProviders::FileContentTest < ActiveSupport::TestCase
  YAML_TEXT = "service: blog\nimage: acme/blog\n".freeze

  setup { Rails.cache.clear }

  def client(provider, repository = "acme/blog")
    GitConnection.create!(name: provider, provider: provider, token: "token_#{provider}_1234").client_for(repository)
  end

  # Providers wrap the base64 at 60 columns; the decoder must not care.
  def encoded = { type: "file", encoding: "base64", content: Base64.encode64(YAML_TEXT) }

  test "github reads the file at a ref through the contents API, once" do
    url = "GET https://api.github.com/repos/acme/blog/contents/config/deploy.yml?ref=v1.2"
    stub_http(url => [ 200, encoded ]) do |calls|
      github = client("github")
      assert_equal YAML_TEXT, github.file_content("config/deploy.yml", ref: "v1.2")
      assert_equal YAML_TEXT, github.file_content("config/deploy.yml", ref: "v1.2")
      assert_equal 1, calls.size
    end
  end

  test "a missing file is nil, other errors still raise" do
    github = client("github")
    stub_http("GET https://api.github.com/repos/acme/blog/contents/config/deploy.yml?ref=abc" => [ 404 ]) do
      assert_nil github.file_content("config/deploy.yml", ref: "abc")
    end
    stub_http("GET https://api.github.com/repos/acme/blog/contents/config/deploy.yml?ref=def" => [ 401 ]) do
      assert_raises(GitProviders::Error) { github.file_content("config/deploy.yml", ref: "def") }
    end
  end

  test "gitlab encodes the whole file path as one segment" do
    url = "GET https://gitlab.com/api/v4/projects/acme%2Fapps%2Fblog/repository/files/config%2Fdeploy.yml?ref=main"
    stub_http(url => [ 200, encoded.merge(file_path: "config/deploy.yml") ]) do
      assert_equal YAML_TEXT, client("gitlab", "acme/apps/blog").file_content("config/deploy.yml", ref: "main")
    end
  end

  test "gitee uses the contents API like github" do
    url = "GET https://gitee.com/api/v5/repos/acme/blog/contents/config/deploy.production.yml?ref=abc"
    stub_http(url => [ 200, encoded ]) do |calls|
      assert_equal YAML_TEXT, client("gitee").file_content("config/deploy.production.yml", ref: "abc")
      assert_equal "token token_gitee_1234", calls.first[:headers]["authorization"]
    end
  end
end

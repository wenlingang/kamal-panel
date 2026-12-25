require "test_helper"

class GitProviders::ChangeRequestsTest < ActiveSupport::TestCase
  def client(provider, repository = "acme/blog")
    GitConnection.create!(name: provider, provider: provider, token: "token_#{provider}_1234").client_for(repository)
  end

  def commit(message, sha: SecureRandom.hex(20))
    GitProviders::Commit.new(sha:, title: message.lines.first.to_s.strip, message:, author_name: "Dev",
                             author_avatar: nil, committed_at: Time.current, web_url: "https://example.test/#{sha}")
  end

  test "github reads merge commits and squash commits, newest first and each once" do
    requests = client("github").change_requests([
      commit("Merge pull request #42 from someone/fix-login\n\nFix login on Safari\n\nlonger body"),
      commit("Add search (#41)"),
      commit("fix typo"),
      commit("Revert \"Add search (#41)\""),
      commit("Add search (#41)\n\n* wip\n* more")
    ])

    assert_equal [ 42, 41 ], requests.map(&:number)
    assert_equal "Fix login on Safari", requests.first.title
    assert_equal "Add search", requests.second.title
    assert_equal "https://github.com/acme/blog/pull/42", requests.first.web_url
  end

  test "github falls back to the subject when a merge commit has no body" do
    requests = client("github").change_requests([ commit("Merge pull request #7 from fork/main") ])

    assert_equal [ 7 ], requests.map(&:number)
    assert_equal "Merge pull request #7 from fork/main", requests.first.title
  end

  test "gitlab reads only merge requests of this project" do
    gitlab = client("gitlab", "group/Blog")
    requests = gitlab.change_requests([
      commit("Merge branch 'feature' into 'main'\n\nAdd search\n\nCloses #3\n\nSee merge request group/blog!12"),
      commit("Merge branch 'x' into 'main'\n\nOther project\n\nSee merge request other/blog!13"),
      commit("Add search (#41)"),
      commit("plain commit")
    ])

    assert_equal [ 12 ], requests.map(&:number)
    assert_equal "Add search", requests.first.title
    assert_equal "https://gitlab.com/group/Blog/-/merge_requests/12", requests.first.web_url
  end

  test "gitee reads its merge commits" do
    requests = client("gitee").change_requests([
      commit("!5 修复登录\nMerge pull request !5 from dev/fix"),
      commit("!6 not a merge commit")
    ])

    assert_equal [ 5 ], requests.map(&:number)
    assert_equal "修复登录", requests.first.title
    assert_equal "https://gitee.com/acme/blog/pulls/5", requests.first.web_url
  end
end

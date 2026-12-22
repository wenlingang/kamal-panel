require "test_helper"

class Api::DeployGatesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read,
                                      destination: "production")
    @token = @managed_app.regenerate_hook_token!
  end

  def ask(token: @token)
    get "/api/deploy_gate", headers: { "Authorization" => "Bearer #{token}" }
  end

  test "200 when deploys are allowed" do
    ask
    assert_response :ok
  end

  test "423 with the reason while frozen or paused" do
    DeployFreeze.create!(managed_app: @managed_app, starts_at: 1.minute.ago, reason: "release week")
    ask
    assert_response :locked
    assert_match "release week", response.body
    assert_equal "text/plain", response.media_type

    DeployFreeze.update_all(ends_at: Time.current)
    @managed_app.pause_deploys!(user: nil, reason: "rolled back to v1")
    ask
    assert_response :locked
    assert_match "rolled back to v1", response.body
  end

  test "401 for an unknown token" do
    ask(token: "nope")
    assert_response :unauthorized
  end

  test "the generated pre-deploy hook asks the gate first and stops only on a 423" do
    script = HookScript.new(@managed_app, base_url: "https://panel.example", token: "t").pre_deploy

    assert_operator script.index("/api/deploy_gate"), :<, script.index("/api/deploys")
    assert_includes script, '= "423" ]; then'
    assert_equal 1, script.scan("exit 1").size
    assert_includes script, "|| true"
  end

  # Runs the real script with a stand-in curl that answers the gate with `status`.
  def run_pre_deploy(command:, status:)
    script = HookScript.new(@managed_app, base_url: "https://panel.example", token: "t").pre_deploy
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "curl"), <<~SH)
        #!/bin/sh
        case "$*" in *deploy_gate*) printf 'frozen for the holidays\n#{status}' ;; esac
        exit 0
      SH
      File.write(File.join(dir, "hook"), script)
      File.chmod(0o755, File.join(dir, "curl"), File.join(dir, "hook"))
      system({ "PATH" => "#{dir}:#{ENV['PATH']}", "KAMAL_COMMAND" => command }, File.join(dir, "hook"),
             out: File::NULL, err: File::NULL)
    end
  end

  test "the gate stops a deploy on a 423 but never a rollback, which runs the same hook" do
    assert_not run_pre_deploy(command: "deploy", status: 423)
    assert run_pre_deploy(command: "deploy", status: 200)
    assert run_pre_deploy(command: "deploy", status: "000")
    assert run_pre_deploy(command: "rollback", status: 423)
  end
end

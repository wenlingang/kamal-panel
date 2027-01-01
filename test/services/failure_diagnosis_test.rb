require "test_helper"

class FailureDiagnosisTest < ActiveSupport::TestCase
  def key_for(output) = FailureDiagnosis.call(output)&.fetch("key")

  test "names common kamal failures" do
    {
      "ERROR (SSHKit::Command::Failed): docker stderr: Error: target failed to become healthy within configured timeout (30s)" => "health_check_failed",
      "Deploy lock found. Run 'kamal lock help' for more information" => "deploy_lock",
      "ERROR (Net::SSH::AuthenticationFailed): Authentication failed for user deploy@10.0.0.1" => "ssh_auth",
      "ERROR (Errno::ECONNREFUSED): Connection refused - connect(2) for 10.0.0.1:22" => "ssh_unreachable",
      "Error response from daemon: Head https://ghcr.io/v2/acme/blog/manifests/abc: unauthorized" => "registry_auth",
      "Error response from daemon: manifest for ghcr.io/acme/blog:abc123 not found: manifest unknown" => "image_missing",
      "docker stderr: Error response from daemon: failed to resolve reference \"ghcr.io/acme/blog:abc123\": ghcr.io/acme/blog:abc123: not found" => "image_missing",
      "The app version 'abc123' is not available as a container (use 'kamal app containers' for available versions)" => "rollback_unavailable",
      "ERROR (Kamal::ConfigurationError): accessories/db: port \"3306\" must name a bind address — \"127.0.0.1:PORT:PORT\" to keep it private" => "accessory_port_unbound",
      "write /var/lib/docker/tmp: no space left on device" => "disk_full",
      "Bind for 0.0.0.0:5432 failed: port is already allocated" => "port_in_use",
      "bash: docker: command not found" => "docker_missing",
      "permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock" => "docker_permission",
      "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock" => "docker_permission",
      "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" => "docker_daemon_down",
      "failed to connect to the docker API at unix:///var/run/docker.sock; check if the path is correct" => "docker_daemon_down",
      "ERROR: failed to solve: failed to compute cache key: \"/config/master.key\": not found" => "build_copy_missing",
      "npm error Missing script: \"build\"" => "build_npm_script",
      "Could not resolve host: github.com" => "network",
      "ERROR (RuntimeError): kamal-proxy version v0.8.7 is too old, run `kamal proxy reboot` in order to update to at least v0.9.0" => "proxy_too_old",
      "some output\n[面板] 执行超时，已终止" => "timed_out"
    }.each do |output, expected|
      assert_equal expected, key_for(output), "expected #{expected} for: #{output}"
    end
  end

  test "pulls the named detail out of the output" do
    assert_equal({ "key" => "secret_missing", "args" => { "name" => "DATABASE_URL" } },
                 FailureDiagnosis.call("ERROR (Kamal::ConfigurationError): Secret 'DATABASE_URL' not found in .kamal/secrets"))
    assert_equal "deploy@10.0.0.1", FailureDiagnosis.call("Authentication failed for user deploy@10.0.0.1")["args"]["user"]
  end

  # proxy_restart can't fix an outdated kamal-proxy, and a member can't run the reboot: the fix
  # names the button an admin uses. Other things being "too old" are not this.
  test "an outdated kamal-proxy points at the Actions tab's proxy reboot" do
    output = "ERROR (RuntimeError): kamal-proxy version v0.8.7 is too old, run `kamal proxy reboot` in order to update to at least v0.9.0"
    assert_equal "proxy_too_old", key_for("Pulling image...\n" + output)

    %i[en zh-CN].each do |locale|
      fix = FailureDiagnosis.explain({ "key" => "proxy_too_old" }, locale:)[:fix]
      button = I18n.t("managed_apps.actions_panel.proxy.reboot", locale:).delete_suffix("…")
      assert_includes fix, button, "#{locale} fix should name the button"
    end
    assert_not_equal "proxy_too_old", key_for("Your bundler version is too old")
  end

  test "missing Docker points at the Actions tab's host setup instead of a command only a shell can run" do
    %i[en zh-CN].each do |locale|
      fix = FailureDiagnosis.explain({ "key" => "docker_missing" }, locale:)[:fix]
      assert_includes fix, I18n.t("managed_apps.actions_panel.housekeeping.bootstrap", locale:)
      assert_not_includes fix, "kamal server bootstrap"
    end
  end

  test "nothing recognisable gives no diagnosis" do
    assert_nil FailureDiagnosis.call("everything went sideways in a new way")
    assert_nil FailureDiagnosis.call(nil)
  end

  test "only the tail of a long output is read" do
    early = "no space left on device\n" + ("progress\n" * FailureDiagnosis::TAIL_LINES)
    assert_nil FailureDiagnosis.call(early)
  end

  test "every rule has words in both languages" do
    FailureDiagnosis::KEYS.each do |key|
      %i[en zh-CN].each do |locale|
        explained = FailureDiagnosis.explain({ "key" => key, "args" => {} }, locale:)
        assert explained[:cause].present?, "#{key} has no #{locale} cause"
        assert explained[:fix].present?, "#{key} has no #{locale} fix"
      end
    end
  end

  test "an unknown key explains nothing" do
    assert_nil FailureDiagnosis.explain({ "key" => "from_the_future" })
  end
end

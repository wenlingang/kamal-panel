require "test_helper"

# A kamal-proxy older than this Kamal requires is named before a deploy runs into it.
class OutdatedProxiesTest < ActionDispatch::IntegrationTest
  setup do
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("accessory_deploy.yml").read, destination: "production")
    @minimum = @managed_app.parsed_config.minimum_proxy_version
  end

  def collect(stdout_by_host)
    session = Object.new
    session.define_singleton_method(:capture_many) do |hosts|
      hosts.index_with { |host| Collectors::SshSession::Result.new(host:, stdout: stdout_by_host.fetch(host), error: nil) }
    end
    original = Collectors::SshSession.method(:new)
    Collectors::SshSession.define_singleton_method(:new) { |*| session }
    Collectors::ProxyCollector.call(@managed_app)
  ensure
    Collectors::SshSession.define_singleton_method(:new, original)
  end

  def image_line(tag) = "panel-proxy-image=basecamp/kamal-proxy:#{tag}\n"

  def outdated = ManagedAppStatus.new(@managed_app).outdated_proxies

  test "only hosts below the minimum are reported, and a reboot clears them" do
    collect("10.0.0.1" => "#{image_line("v0.8.7")}{}\n", "10.0.0.2" => "#{image_line(@minimum)}{}\n")
    assert_equal [ { host: "10.0.0.1", version: "v0.8.7", minimum: @minimum } ], outdated

    travel 1.minute do
      collect("10.0.0.1" => "#{image_line(@minimum)}{}\n", "10.0.0.2" => "#{image_line(@minimum)}{}\n")
      assert_empty outdated
    end
  end

  test "an unknown version says nothing, and the routes are still read" do
    routes = { "blog-web-production" => { "targets" => [ "blog-web-production-abc1234:80" ], "state" => "running" } }.to_json
    collect("10.0.0.1" => "#{image_line("latest")}#{routes}\n", "10.0.0.2" => "#{routes}\n")

    assert_empty outdated
    assert_equal [ "blog-web-production-abc1234:80" ], ProxyTarget.latest_for(@managed_app).map(&:target).uniq
  end

  test "named on the deploy tab, next to the reboot button, and once per host in the attention list" do
    other = ManagedApp.create!(name: "shop", config_yaml: @managed_app.config_yaml.sub("service: blog", "service: shop"), destination: "production")
    [ @managed_app, other ].each do |app|
      ProxyTarget.create!(managed_app: app, host: "10.0.0.1", reachable: true, proxy_version: "v0.8.7", observed_at: Time.current)
    end
    sign_in_as users(:two)

    get managed_app_path(@managed_app, tab: "deploy")
    assert_select ".outdated-proxies li", text: "10.0.0.1 · v0.8.7"
    get managed_app_path(@managed_app, tab: "actions")
    assert_select "#action-group-proxy .outdated-proxies li", text: "10.0.0.1 · v0.8.7"

    items = AttentionItems.new(users(:two)).items.select { |item| item.message_key == "proxy_too_old" }
    assert_equal [ "proxy_too_old:10.0.0.1:#{@minimum}" ], items.map(&:key)
    assert_includes items.first.message, "v0.8.7"

    # Upgraded from the other app: this one's row is merely old.
    ProxyTarget.create!(managed_app: other, host: "10.0.0.1", reachable: true, proxy_version: @minimum, observed_at: 1.second.from_now)
    assert_empty AttentionItems.new(users(:two)).items.select { |item| item.message_key == "proxy_too_old" }
  end
end

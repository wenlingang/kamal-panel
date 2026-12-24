require "test_helper"
require "socket"

class OutboundHttpTest < ActiveSupport::TestCase
  test "link-local and cloud metadata addresses are blocked, private and loopback are not" do
    %w[169.254.169.254 169.254.0.23 100.100.100.200 0.0.0.0 fe80::1 fd00:ec2::254
       ::ffff:169.254.169.254 fe80::1%en0].each do |address|
      assert OutboundHttp.blocked?(address), "#{address} should be blocked"
    end
    %w[127.0.0.1 ::1 10.0.0.5 172.16.3.4 192.168.1.10 100.100.100.201 fd00::1 8.8.8.8
       2606:4700::1111].each do |address|
      assert_not OutboundHttp.blocked?(address), "#{address} should be allowed"
    end
  end

  test "a URL naming a metadata address is refused before any connection" do
    [ "http://169.254.169.254/latest/meta-data/", "http://[fd00:ec2::254]/", "http://100.100.100.200/",
      "https://[::ffff:a9fe:a9fe]/" ].each do |url|
      error = assert_raises(OutboundHttp::BlockedAddressError) { OutboundHttp.request(:get, url, timeout: 1) }
      assert_match "metadata", error.message
    end
  end

  test "a name that resolves to loopback is reached through the checked address" do
    server = TCPServer.new("127.0.0.1", 0)
    received = Queue.new
    thread = Thread.new do
      client = server.accept
      request = +""
      request << client.gets until request.end_with?("\r\n\r\n")
      received << request
      client.write "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
      client.close
    end

    with_env("http_proxy" => nil, "HTTP_PROXY" => nil, "no_proxy" => nil) do
      response = OutboundHttp.request(:get, "http://localhost:#{server.addr[1]}/ping", timeout: 2)
      assert_equal "ok", response.body
    end
    assert_match(/^Host: localhost:\d+\r$/, received.pop)
  ensure
    thread&.kill
    server&.close
  end

  private
    def with_env(values)
      saved = values.keys.to_h { |key| [ key, ENV[key] ] }
      values.each { |key, value| ENV[key] = value }
      yield
    ensure
      saved.each { |key, value| ENV[key] = value }
    end
end

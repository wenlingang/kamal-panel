require "test_helper"
require "socket"

class OutboundHttpTest < ActiveSupport::TestCase
  test "link-local and cloud metadata addresses are blocked, private and loopback are not" do
    %w[169.254.169.254 169.254.0.23 100.100.100.200 0.0.0.0 fe80::1 fd00:ec2::254
       ::ffff:169.254.169.254 fe80::1%en0 64:ff9b::a9fe:a9fe].each do |address|
      assert OutboundHttp.blocked?(address), "#{address} should be blocked"
    end
    %w[127.0.0.1 ::1 10.0.0.5 172.16.3.4 192.168.1.10 100.100.100.201 fd00::1 8.8.8.8
       2606:4700::1111].each do |address|
      assert_not OutboundHttp.blocked?(address), "#{address} should be allowed"
    end
  end

  test "a URL naming a metadata address is refused before any connection" do
    [ "http://169.254.169.254/latest/meta-data/", "http://[fd00:ec2::254]/", "http://100.100.100.200/",
      "https://[::ffff:a9fe:a9fe]/", "http://2852039166/", "http://0xa9fea9fe/", "http://0251.0376.0251.0376/" ].each do |url|
      # Also behind a proxy: the literal is refused before Net::HTTP decides where to connect.
      with_env("http_proxy" => "http://127.0.0.1:9", "https_proxy" => "http://127.0.0.1:9") do
        error = assert_raises(OutboundHttp::BlockedAddressError) { OutboundHttp.request(:get, url, timeout: 1) }
        assert_match "metadata", error.message
      end
    end
  end

  test "a name is reached through the normal connect and keeps its Host header" do
    with_server do |port, received|
      response = OutboundHttp.request(:get, "http://localhost:#{port}/ping", timeout: 2)
      assert_equal "ok", response.body
      assert_match(/^Host: localhost:\d+\r$/, received.pop)
    end
  end

  test "the address a name actually connected to is checked before the request is sent" do
    original = OutboundHttp.method(:blocked?)
    OutboundHttp.define_singleton_method(:blocked?) { |address| %w[127.0.0.1 ::1].include?(address) || original.call(address) }
    with_server do |port, received|
      error = assert_raises(OutboundHttp::BlockedAddressError) do
        OutboundHttp.request(:post, "http://localhost:#{port}/hook", body: "secret", timeout: 2)
      end
      assert_match(/localhost resolves to (127\.0\.0\.1|::1)/, error.message)
      assert_empty received
    end
  ensure
    OutboundHttp.define_singleton_method(:blocked?, original)
  end

  private
    # A one-shot HTTP server on loopback; yields its port and a queue that receives the request
    # head if one arrives. Proxy variables are cleared so the request goes straight to it.
    def with_server
      server = TCPServer.new("127.0.0.1", 0)
      received = Queue.new
      thread = Thread.new do
        client = server.accept
        head = +""
        while (line = client.gets)
          head << line
          break if line == "\r\n"
        end
        received << head unless head.empty?
        client.write "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
        client.close
      rescue IOError, SystemCallError
        nil
      end
      with_env(%w[http_proxy HTTP_PROXY https_proxy HTTPS_PROXY].index_with { nil }) do
        yield server.addr[1], received
      end
    ensure
      thread&.kill
      server&.close
    end

    def with_env(values)
      saved = values.keys.to_h { |key| [ key, ENV[key] ] }
      values.each { |key, value| ENV[key] = value }
      yield
    ensure
      saved.each { |key, value| ENV[key] = value }
    end
end

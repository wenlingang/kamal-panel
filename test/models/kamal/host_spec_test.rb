require "test_helper"

class Kamal::HostSpecTest < ActiveSupport::TestCase
  # Each expectation matches what SSHKit::Host reads from the same string (checked against SSHKit
  # 1.25), so the panel connects to the machine Kamal deploys to.
  test "parses the host shapes Kamal accepts" do
    {
      "10.0.0.5" => [ "10.0.0.5", nil, nil ],
      "deploy@10.0.0.5" => [ "10.0.0.5", "deploy", nil ],
      "deploy@web-1.internal:2222" => [ "web-1.internal", "deploy", 2222 ],
      "web-1.internal:2222" => [ "web-1.internal", nil, 2222 ],
      "::1" => [ "::1", nil, nil ],
      "2001:db8::5" => [ "2001:db8::5", nil, nil ],
      "[::1]" => [ "::1", nil, nil ],
      "[2001:db8::5]:2222" => [ "2001:db8::5", nil, 2222 ]
    }.each do |string, (hostname, user, port)|
      spec = Kamal::HostSpec.parse(string)

      assert spec, "#{string.inspect} should parse"
      assert_equal [ hostname, user, port ], [ spec.hostname, spec.user, spec.port ], string
    end
  end

  test "rejects shapes SSHKit misreads and anything with injection characters" do
    [
      "deploy@[::1]",          # SSHKit reads host "["
      "deploy@[::1]:2222",
      "deploy@::1",            # SSHKit reads host ""
      "user@host@evil",
      "-oProxyCommand=x",
      "deploy@-oProxyCommand=x",
      "-deploy@host",
      "host:0",
      "host:65536",
      "host:22:22",
      "[::1%eth0]",
      "[not-ipv6]:22",
      "[::ffff:10.0.0.1]",     # SSHKit's bracket parser takes hex and colons only
      "fe80::1%eth0",
      "host name",
      "host;id",
      "",
      nil,
      42
    ].each do |string|
      assert_nil Kamal::HostSpec.parse(string), "#{string.inspect} should be rejected"
    end
  end
end

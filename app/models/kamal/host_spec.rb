# One entry of servers: as Kamal (SSHKit) reads it: "host", "user@host", "host:port",
# "user@host:port", a bare IPv6 address, or a bracketed one ("[::1]", "[::1]:2222"). SSHKit 1.x
# misparses a user in front of an IPv6 address ("deploy@[::1]" becomes host "["), so those are
# rejected rather than read differently from Kamal, and so is an embedded IPv4 inside brackets
# ("[::ffff:10.0.0.1]"), which SSHKit cannot parse at all.
#
# The string as written stays the host's identity everywhere in the panel (observations, --hosts,
# log queries), because that is the string Kamal matches --hosts against. Only the SSH connection
# needs the parts.
class Kamal::HostSpec
  # Host name / IPv4: alphanumerics, dot, underscore, hyphen; no leading hyphen (it would read as an
  # option to ssh).
  NAME = /(?!-)[A-Za-z0-9_.-]{1,255}/
  USER = /(?!-)[A-Za-z0-9_.-]{1,64}/
  PORT = /[1-9][0-9]{0,4}/

  NAME_FORMAT = /\A(?:(?<user>#{USER})@)?(?<name>#{NAME})(?::(?<port>#{PORT}))?\z/
  BRACKETED_FORMAT = /\A\[(?<name>[0-9A-Fa-f:]+)\](?::(?<port>#{PORT}))?\z/
  BARE_IPV6_FORMAT = /\A(?<name>[0-9A-Fa-f:.]+)\z/

  attr_reader :hostname, :user, :port

  # nil when the string is none of the accepted shapes.
  def self.parse(string)
    return nil unless string.is_a?(String)

    if (match = BRACKETED_FORMAT.match(string))
      return nil unless ipv6?(match[:name])
    elsif (match = NAME_FORMAT.match(string))
      nil
    elsif (match = BARE_IPV6_FORMAT.match(string))
      return nil unless ipv6?(match[:name])
    else
      return nil
    end

    port = match.names.include?("port") ? match[:port]&.to_i : nil
    return nil if port && !port.between?(1, 65535)

    new(hostname: match[:name], user: match.names.include?("user") ? match[:user] : nil, port:)
  end

  def self.ipv6?(address)
    !address.include?("%") && Resolv::IPv6::Regex.match?(address)
  end

  def initialize(hostname:, user: nil, port: nil)
    @hostname = hostname
    @user = user
    @port = port
  end
end

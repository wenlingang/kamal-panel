require "net/http"
require "ipaddr"

# The one place the panel talks HTTP to the outside world (Git platforms, image registries, alert
# notification webhooks).
# Everything goes through .request so timeouts are never forgotten, and so tests can swap the
# adapter for a canned one instead of reaching the network (no WebMock in this repo).
module OutboundHttp
  TIMEOUT = 5 # seconds, both open and read: a slow platform must not hold a page hostage

  # Network-level failures, folded into one class so callers rescue one thing.
  class Error < StandardError; end
  # The certificate couldn't be verified: worth telling apart, since the fix (trust a CA) differs.
  class TlsError < Error; end
  class BlockedAddressError < Error; end

  # Cloud metadata services answer on these with the host's instance credentials. Nothing the
  # panel talks to (webhooks, Git hosts, registries, S3-compatible stores) lives there, so a URL
  # that resolves to one is refused. Private and loopback ranges stay reachable: self-hosted
  # GitLab, MinIO or a webhook relay on the LAN are normal setups.
  BLOCKED_NETWORKS = [
    "169.254.0.0/16",   # IPv4 link-local: AWS/GCP/Azure/Tencent metadata
    "100.100.100.200/32", # Aliyun metadata
    "0.0.0.0/8",
    "fe80::/10",        # IPv6 link-local
    "fd00:ec2::254/128" # AWS metadata over IPv6
  ].map { |cidr| IPAddr.new(cidr) }.freeze

  NETWORK_ERRORS = [
    Timeout::Error, SocketError, SystemCallError, IOError, EOFError, OpenSSL::SSL::SSLError,
    Net::HTTPBadResponse, Net::ProtocolError
  ].freeze

  # adapter: ->(uri, request, timeout) { Net::HTTPResponse }
  mattr_accessor :adapter

  module_function

  # verb: :get, :head or :post (body: a String, for notification webhooks). Returns the
  # Net::HTTPResponse whatever its status; deciding what a 404 means is the caller's business.
  # ca_certificate: PEM (one or more certificates) trusted for this request on top of the system
  # store, for self-hosted servers behind a private CA.
  # body_stream: an IO sent as the body without reading it into memory (a backup file); the caller
  # sets Content-Length.
  def request(verb, url, headers: {}, body: nil, body_stream: nil, timeout: TIMEOUT, ca_certificate: nil)
    uri = URI.parse(url)
    raise Error, "unsupported URL scheme: #{uri.scheme.inspect}" unless %w[http https].include?(uri.scheme)

    request = Net::HTTP.const_get(verb.to_s.capitalize).new(uri, headers.merge("User-Agent" => "kamal-panel"))
    request.body = body unless body.nil?
    request.body_stream = body_stream unless body_stream.nil?
    if adapter
      adapter.call(uri, request, timeout)
    else
      perform(uri, request, timeout, cert_store: cert_store(ca_certificate))
    end
  rescue URI::InvalidURIError => e
    raise Error, e.message
  rescue OpenSSL::SSL::SSLError => e
    raise TlsError, "#{e.class}: #{e.message}"
  rescue *NETWORK_ERRORS => e
    raise Error, "#{e.class}: #{e.message}"
  end

  # Connects to an address that passed the check rather than resolving the name again, so a DNS
  # answer that changes between the check and the connect can't slip a metadata address in. The
  # name still goes out as Host and TLS SNI, and the certificate is verified against it. Like a
  # plain socket open, the next address is tried when one can't be reached (an AAAA record on a
  # host without IPv6); only the connect is retried, never a request that was sent.
  def perform(uri, request, timeout, cert_store: nil)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = http.read_timeout = http.ssl_timeout = timeout
    http.cert_store = cert_store if cert_store
    # Behind an HTTP proxy (http_proxy/https_proxy) the proxy resolves and connects; the name may
    # not even resolve here.
    addresses = http.proxy? ? [ nil ] : allowed_addresses(uri.hostname, timeout)
    connect(http, addresses)
    begin
      http.request(request)
    ensure
      http.finish if http.started?
    end
  end

  CONNECT_ERRORS = [ Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EADDRNOTAVAIL,
                     Net::OpenTimeout ].freeze

  def connect(http, addresses)
    addresses.each_with_index do |address, index|
      http.ipaddr = address if address
      return http.start
    rescue *CONNECT_ERRORS
      raise if index == addresses.size - 1
    end
  end

  # Refuses when any address is blocked, not just the first: a round-robin answer must not pass on
  # one try and hit metadata on the next.
  def allowed_addresses(host, timeout)
    addresses = resolve(host, timeout)
    raise SocketError, "#{host}: no address" if addresses.empty?

    if (blocked = addresses.find { |address| blocked?(address) })
      raise BlockedAddressError, "#{host} resolves to #{blocked}, a link-local or cloud metadata address"
    end
    addresses
  end

  def resolve(host, timeout)
    return [ IPAddr.new(host).to_s ] if ip_literal?(host)

    Addrinfo.getaddrinfo(host, nil, nil, :STREAM, timeout:).map(&:ip_address).uniq
  end

  def blocked?(address)
    ip = IPAddr.new(address.to_s.sub(/%.*\z/, ""))
    ip = ip.native # ::ffff:169.254.169.254 is the IPv4 address
    BLOCKED_NETWORKS.any? { |network| network.family == ip.family && network.include?(ip) }
  end

  def ip_literal?(host)
    IPAddr.new(host)
    true
  rescue IPAddr::InvalidAddressError
    false
  end

  # nil without extra certificates, so Net::HTTP keeps its own default store.
  def cert_store(pem)
    certificates = parse_certificates(pem)
    return if certificates.empty?

    store = OpenSSL::X509::Store.new
    store.set_default_paths
    certificates.each { |certificate| store.add_cert(certificate) }
    store
  end

  # Every certificate in a PEM bundle. Raises OpenSSL::X509::CertificateError on garbage.
  def parse_certificates(pem)
    blocks = pem.to_s.scan(/-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----/m)
    raise OpenSSL::X509::CertificateError, "no certificate found" if blocks.empty? && pem.present?

    blocks.map { |block| OpenSSL::X509::Certificate.new(block) }
  end

  # Runs the block over items on a few threads. Used where a page needs one remote answer per row
  # (CI status, image presence): sequential calls would add up to seconds, and per-row frames would
  # tie up one server thread per row instead. Exceptions are returned in place, not raised, so one
  # bad row can't sink the others. The thread pool itself lives in ParallelMap, shared with the log
  # query (one SSH session per host).
  def parallel_map(items, threads: 8, &block)
    ParallelMap.call(items, threads:, &block)
  end
end

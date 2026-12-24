require "net/ssh"

# A host key recorded on first connection (see Collectors::KnownHosts). `host` is the known_hosts
# style name: the host as written in deploy.yml, or "[host]:port" off port 22, plus the jump host
# when there is one (the same private IP behind two bastions is two different machines).
class SshHostKey < ApplicationRecord
  validates :host, :key_type, :public_key, :fingerprint, presence: true

  def self.host_alias(host, ssh_options)
    port = ssh_options[:port]
    name = port.nil? || port.to_i == 22 ? host.to_s : "[#{host}]:#{port}"
    proxy = ssh_options[:proxy]
    proxy.respond_to?(:jump_proxies) ? "#{name} via #{proxy.jump_proxies}" : name
  end

  def self.remember!(host, key)
    create_or_find_by!(host:, key_type: key.ssh_type) do |record|
      record.public_key = [ key.to_blob ].pack("m0")
      record.fingerprint = key.fingerprint("sha256")
    end
  end

  def to_key
    Net::SSH::Buffer.new(public_key.unpack1("m0")).read_key
  end
end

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

  # Only reached when net-ssh found no key for the host. Another connection may have recorded one
  # in the meantime: anything but the very same key is a mismatch, never a second trusted key.
  def self.remember!(host, key)
    blob = [ key.to_blob ].pack("m0")
    mismatch = -> { Net::SSH::HostKeyMismatch.new("fingerprint #{key.fingerprint("sha256")} does not match for #{host.inspect}") }
    other_type = -> { where(host:).where.not(key_type: key.ssh_type).exists? }
    raise mismatch.call if other_type.call

    record = create_or_find_by!(host:, key_type: key.ssh_type) do |new_record|
      new_record.public_key = blob
      new_record.fingerprint = key.fingerprint("sha256")
    end
    raise mismatch.call if record.public_key != blob
    if other_type.call
      record.destroy if record.previously_new_record?
      raise mismatch.call
    end

    record
  end

  def to_key
    Net::SSH::Buffer.new(public_key.unpack1("m0")).read_key
  end
end

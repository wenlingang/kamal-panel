require "net/ssh"

# Net::SSH's :known_hosts hook, backed by SshHostKey. With verify_host_key: :accept_new the first key
# a host shows is remembered; a different key later raises Net::SSH::HostKeyMismatch until an admin
# resets it on the app page.
module Collectors
  module KnownHosts
    def self.search_for(host, options = {})
      # Fail closed: a record we cannot read must not turn the host back into "never seen".
      keys = SshHostKey.where(host:).map do |record|
        record.to_key
      rescue StandardError, NotImplementedError => e
        raise Net::SSH::Exception, "#{host} 记录的主机公钥无法解析（#{e.class}），请管理员在应用概览里重置主机指纹"
      end
      Net::SSH::HostKeys.new(keys, host, self, options)
    end

    def self.add(host, key, _options = {})
      SshHostKey.remember!(host, key)
    end
  end
end

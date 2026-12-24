require "net/ssh"

# Net::SSH's :known_hosts hook, backed by SshHostKey. With verify_host_key: :accept_new the first key
# a host shows is remembered; a different key later raises Net::SSH::HostKeyMismatch until an admin
# resets it on the app page.
module Collectors
  module KnownHosts
    def self.search_for(host, options = {})
      keys = SshHostKey.where(host:).filter_map do |record|
        record.to_key
      rescue StandardError => e
        Rails.logger.error("[Collectors::KnownHosts] 无法解析 #{host} 记录的主机公钥：#{e.class}: #{e.message}")
        nil
      end
      Net::SSH::HostKeys.new(keys, host, self, options)
    end

    def self.add(host, key, _options = {})
      SshHostKey.remember!(host, key)
    end
  end
end

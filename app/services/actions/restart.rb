module Actions
  # `app boot` always gets the running version explicitly (require_version!);
  # otherwise Kamal would try to derive the version number from git and fail.
  class Restart < Base
    # Optional: one of the app's hosts, to restart there only (--hosts).
    def self.target_kind = :host
    def self.requires_version? = true

    def cli_args
      args = [ "app", "boot", "--version", require_version! ]
      args += [ "--hosts", hosts_filter(validated_target) ] if target
      args
    end

    def affected_hosts = target ? [ target ] : super

    private
      # Kamal matches --hosts with File.fnmatch, where "[::1]" is a character class and matches
      # nothing; escaped brackets match themselves. Host names never contain other glob characters.
      def hosts_filter(host) = host.gsub(/[\[\]]/) { "\\#{_1}" }
  end
end

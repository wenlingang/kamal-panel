module Actions
  # `server bootstrap` installs Docker on every host of the app that lacks it, by piping
  # get.docker.com into sh as root (or via sudo), and adds the SSH user to the docker group. Hosts
  # that already have Docker are left alone. Root on hosts the panel otherwise only deploys to
  # (changes_host?, so admins only).
  class ServerBootstrap < Base
    def self.changes_host? = true

    def cli_args = [ "server", "bootstrap", "--version", version_for_lock ]

    # bootstrap runs on KAMAL.hosts: app hosts and accessory hosts alike.
    def affected_hosts = managed_app.parsed_config.all_hosts
  end
end

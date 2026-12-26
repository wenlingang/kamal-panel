module Actions
  # `proxy reboot` stops and removes kamal-proxy and boots a new container from the image and run
  # config the current Kamal wants. That is the way out when deploy refuses with "kamal-proxy
  # version … is too old" after a Kamal upgrade, and how a changed proxy run config takes effect;
  # proxy_restart only restarts the same old container. --rolling does one host at a time, so only
  # one host is down at once, but every app on each host loses its proxy for a moment. It changes
  # what runs on the host for every app there (changes_host?, so admins only), and asks for the
  # typed-name confirmation.
  class ProxyReboot < Base
    def self.changes_host? = true
    def self.confirm_by_name? = true

    # --confirmed skips Kamal's own "Are you sure?" prompt: the panel has no terminal to answer it,
    # the typed app name is the confirmation.
    def cli_args = [ "proxy", "reboot", "--rolling", "--confirmed", "--version", version_for_lock ]
  end
end

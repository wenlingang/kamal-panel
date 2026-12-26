module Actions
  # Runs one alias from the app's deploy.yml (`aliases:`), e.g. `migrate: app exec --reuse
  # "bin/rails db:migrate"`. The panel still never executes a command it was handed: the target is
  # an alias name, and Kamal expands it from the config an admin wrote (configure? is admin-only),
  # so a member gets exactly the one-off commands the admin put there. Only `app exec` /
  # `accessory exec` without a terminal qualify (Kamal::ParsedConfig#alias_refusal).
  #
  # --version is the version running now: `app exec` boots a new container from that image, and
  # `--reuse` execs into the running one; Kamal appends our options after the alias's own words.
  class RunAlias < Base
    def self.target_kind = :alias
    def self.requires_target? = true
    def self.requires_version? = true

    def cli_args = [ validated_target, "--version", require_version! ]

    def affected_hosts = managed_app.parsed_config.alias_hosts(target)
  end
end

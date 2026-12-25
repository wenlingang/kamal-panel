module Actions
  class Start < Base
    def self.requires_version? = true

    # `kamal app start --version V` runs `docker start <service>-<role>-<destination>-V`: it starts the
    # container of that one version, not "whatever was stopped", so a placeholder starts nothing.
    # The version is never taken from the request (starting an older, long-stopped container would
    # change what's live without a deploy's checks): it's the version still running where some host
    # runs one, by data that isn't stale, else the last one a deploy made live, which is what Stop
    # took offline. Only deploys the panel ran or saw running count: a hook report alone is a claim
    # anyone holding the app's report token can make. An app deployed before it was added to the
    # panel has no deploy on record, only the version the panel saw every host converge on.
    def self.version_for(managed_app)
      running = RollbackCandidates.new(managed_app).running_version unless ManagedAppStatus.new(managed_app).stale?
      deployed = managed_app.deploy_events.not_failed.where.not(succeeded_at: nil)
      running || deployed.where(source: "panel").or(deployed.where.not(observed_at: nil)).recent_first.pick(:version) ||
        managed_app.last_converged_version.presence
    end

    def cli_args = [ "app", "start", "--version", require_version! ]
  end
end

module Actions
  class Start < Base
    def self.requires_version? = true

    # `kamal app start --version V` runs `docker start <service>-<role>-<destination>-V`: it starts the
    # container of that one version, not "whatever was stopped", so a placeholder starts nothing.
    # The version is never taken from the request (starting an older, long-stopped container would
    # change what's live without a deploy's checks): it's the version still running where some host
    # runs one, else the last one a deploy made live, which is what Stop took offline.
    def self.version_for(managed_app)
      RollbackCandidates.new(managed_app).running_version ||
        managed_app.deploy_events.not_failed.where.not(succeeded_at: nil).recent_first.pick(:version)
    end

    def cli_args = [ "app", "start", "--version", require_version! ]
  end
end

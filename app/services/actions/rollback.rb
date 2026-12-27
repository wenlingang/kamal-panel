module Actions
  class Rollback < Base
    def self.confirm_by_name? = true
    def self.requires_version? = true
    def self.records_deploy_event? = true

    # Kamal's refusal when a host no longer has that version's container. It is only printed: the
    # command still exits 0, having changed nothing.
    UNAVAILABLE = /The app version '[^']*' is not available as a container/

    # The version goes in twice. `rollback V` sets config.version only after taking the deploy lock,
    # and writing the lock already reads it: without --version Kamal asks git and fails.
    def cli_args
      version = require_version!
      [ "rollback", version, "--version", version ]
    end

    def refused?(output) = output.to_s.match?(UNAVAILABLE)
  end
end

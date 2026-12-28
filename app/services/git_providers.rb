# Clients for the Git platforms an app's source lives on (spec 6). They only read, except for the
# finished deploy's record (create_deployment), and that only when the connection's
# write_deployments is on: no commit statuses, no PR comments. Pull / merge requests a deploy
# brings in are read from commit messages (Base#change_requests).
module GitProviders
  # What ci_status returns, from "stop" to "nothing to say".
  CI_STATUSES = %w[failure running pending success none].freeze
end

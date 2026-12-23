# Two scripts the panel generates and the user voluntarily puts into their own project's
# .kamal/hooks/ (spec 03 §6).
# --max-time 5 and the trailing || true are mandatory: the panel being down or slow must never make the user's deploy fail.
# The one exception is the pre-deploy gate (skipped for `kamal rollback`, which runs the same hook
# and must stay the way out): an explicit 423 from the panel (deploys frozen, or paused
# after a rollback) stops the deploy. Any other outcome — a network error, a timeout, any other
# status — lets it proceed.
class HookScript
  def initialize(managed_app, base_url:, token:)
    @managed_app = managed_app
    @base_url = base_url.to_s.chomp("/")
    @token = token
  end

  def pre_deploy  = script("pre-deploy", "started", gate: true)
  def post_deploy = script("post-deploy", "succeeded")

  private
    attr_reader :managed_app, :base_url, :token

    def script(filename, phase, gate: false)
      <<~SH
        #!/bin/sh
        # .kamal/hooks/#{filename}
        #{gate_check if gate}curl -sf --max-time 5 -X POST "#{base_url}/api/deploys" \\
          -H "Authorization: Bearer #{token}" \\
          -d phase=#{phase} \\
          -d service="$KAMAL_SERVICE" -d destination="$KAMAL_DESTINATION" \\
          -d version="$KAMAL_VERSION" -d performer="$KAMAL_PERFORMER" \\
          -d recorded_at="$KAMAL_RECORDED_AT" -d command="$KAMAL_COMMAND" || true
      SH
    end

    # No -f here: the 423's body is the reason to print. The status line is the last line of the
    # output; anything but 423 (000 for a network error or timeout) falls through to the deploy.
    def gate_check
      <<~SH
        if [ "$KAMAL_COMMAND" != "rollback" ]; then
          gate=$(curl -s --max-time 5 -w '\\n%{http_code}' "#{base_url}/api/deploy_gate" \\
            -H "Authorization: Bearer #{token}" 2>/dev/null)
          if [ "$(printf '%s\\n' "$gate" | tail -n 1)" = "423" ]; then
            printf '%s\\n' "$gate" | sed '$d' >&2
            exit 1
          fi
        fi
      SH
    end
end

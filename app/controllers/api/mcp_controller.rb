module Api
  # The MCP endpoint (Streamable HTTP, stateless JSON subset; see Mcp::Server). Off by default: while
  # the admin hasn't turned it on (settings → MCP), every request gets a plain 404, so the endpoint
  # doesn't advertise itself. Authenticated with a personal ApiToken (Bearer kpm_...), acting as that
  # token's user with phase one's read-only tools.
  class McpController < ActionController::API
    # First, so a panel with MCP off answers 404 to everything, rate-limited or not.
    before_action :require_enabled

    # Keyed by the token's digest, never the header itself: the key lands in the cache store. The
    # per-IP limit bounds guessing with random tokens, each of which would get a fresh bucket.
    rate_limit to: 60, within: 1.minute, by: -> { ApiToken.digest_for(request.authorization) }, name: "token"
    rate_limit to: 300, within: 1.minute, by: -> { request.remote_ip }, name: "ip"

    rescue_from ActionController::TooManyRequests do
      head :too_many_requests
    end

    before_action :require_allowed_origin
    before_action :require_token, only: :handle

    def handle
      message = JSON.parse(request.raw_post)
      response = Mcp::Server.new(user: @api_token.user, api_token: @api_token).handle(message)
      response ? render(json: response) : head(:accepted)
    rescue JSON::ParserError
      render json: Mcp::Server.parse_error, status: :bad_request
    end

    # No server-to-client stream in this subset (the spec's answer for that is 405).
    def stream = head(:method_not_allowed)

    private
      def require_enabled
        head :not_found unless InstanceSetting.mcp_enabled?
      end

      # DNS rebinding guard (MCP transport spec): a browser page on another origin must not reach the
      # endpoint. Clients like Claude Code and Cursor send no Origin.
      def require_allowed_origin
        origin = request.headers["Origin"]
        return if origin.blank?
        return if origin == request.base_url || origin == PanelUrl.base&.chomp("/")

        head :forbidden
      end

      def require_token
        plain = request.headers["Authorization"].to_s[/\ABearer (.+)\z/, 1]
        @api_token = ApiToken.usable(plain)
        if @api_token.nil?
          response.headers["WWW-Authenticate"] = 'Bearer realm="kamal-panel"'
          return head(:unauthorized)
        end

        @api_token.touch_usage!(request.remote_ip)
      end
  end
end

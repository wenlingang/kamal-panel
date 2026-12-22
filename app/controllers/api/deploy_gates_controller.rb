module Api
  # Asked by the generated pre-deploy hook before a deploy run outside the panel (CI, a laptop):
  # 200 when deploys are allowed, 423 with a short plain-text reason while the app is frozen or
  # paused after a rollback. The hook only stops on a 423; anything else lets the deploy proceed.
  class DeployGatesController < ActionController::API
    rate_limit to: 30, within: 1.minute, by: -> { request.headers["Authorization"].to_s }

    rescue_from ActionController::TooManyRequests do
      head :too_many_requests
    end

    def show
      app = ManagedApp.find_by_hook_token(bearer_token)
      return head(:unauthorized) if app.nil?

      reason = app.deploy_block_reason(locale: I18n.default_locale)
      if reason
        render plain: "#{reason}\n", status: :locked
      else
        render plain: "ok\n"
      end
    end

    private
      def bearer_token
        request.headers["Authorization"].to_s[/\ABearer (.+)\z/, 1]
      end
  end
end

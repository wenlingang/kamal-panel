module Api
  # The only reporting entry point (spec 03 §4).
  class DeploysController < ActionController::API
    # version goes into the UI, into alert text, and into the pairing query.
    # This is a separate line of defense from "reported fields never enter any cli_args".
    VERSION_FORMAT = /\A[A-Za-z0-9._-]{1,128}\z/
    TEXT_LIMIT = 255

    rate_limit to: 30, within: 1.minute, by: -> { request.headers["Authorization"].to_s }

    rescue_from ActionController::TooManyRequests do
      head :too_many_requests
    end

    def create
      app = ManagedApp.find_by_hook_token(bearer_token)
      return head(:unauthorized) if app.nil?

      return head(:unprocessable_entity) unless valid_payload?

      case match_status(app)
      when :mismatch
        reject_mismatch(app)
      when :unparsable
        reject_unparsable(app)
      else
        record_and_ingest(app)
      end
    end

    private
      def bearer_token
        request.headers["Authorization"].to_s[/\ABearer (.+)\z/, 1]
      end

      def valid_payload?
        DeployEvents::Ingest::PHASES.include?(params[:phase].to_s) &&
          params[:version].to_s.match?(VERSION_FORMAT)
      end

      def match_status(app)
        params[:service].to_s == app.service &&
          params[:destination].to_s == app.destination.to_s ? :ok : :mismatch
      rescue Kamal::ConfigParser::ParseError
        :unparsable
      end

      def record_and_ingest(app)
        app.update_columns(last_hook_rejection: nil, last_hook_rejection_at: nil) if app.last_hook_rejection.present?

        result = DeployEvents::Ingest.call(managed_app: app, phase: params[:phase],
                                           attributes: ingest_attributes)
        # Only kick off a fan-out when the status has actually changed.
        PollCadence.mark_burst!(app) if result[:changed]

        head :no_content
      end

      # The reason is stored on the app and shown on its page later; the hook script itself only
      # gets the status code. There is no viewer to take a language from here, so it is written in
      # the panel's default language, like the other reasons background work stores.
      def reject_mismatch(app)
        app.reject_hook!(I18n.t("api.deploys.rejections.mismatch", locale: I18n.default_locale,
                                                                   service: params[:service].to_s,
                                                                   destination: params[:destination].to_s))
        head :conflict
      end

      def reject_unparsable(app)
        app.reject_hook!(I18n.t("api.deploys.rejections.unparsable", locale: I18n.default_locale))
        head :conflict
      end

      def ingest_attributes
        { version: params[:version].to_s,
          performer: params[:performer].to_s.truncate(TEXT_LIMIT).presence,
          command: params[:command].to_s.truncate(TEXT_LIMIT).presence,
          recorded_at: parsed_recorded_at }
      end

      # The raw text from the machine, for display only.
      # Never use it for any decision (that would make clock drift a switch for alerts).
      def parsed_recorded_at
        Time.zone.parse(params[:recorded_at].to_s)
      rescue ArgumentError, TypeError
        nil
      end
  end
end

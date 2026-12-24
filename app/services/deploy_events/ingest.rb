module DeployEvents
  # Merge one report into "one deploy attempt".
  class Ingest
    STARTED   = "started".freeze
    SUCCEEDED = "succeeded".freeze
    PHASES    = [ STARTED, SUCCEEDED ].freeze

    DUPLICATE_WINDOW = 1.minute

    # Claim window: how long after, an arriving post still counts as the tail of the same deploy.
    CLAIM_WINDOW = 2.hours

    def self.call(managed_app:, phase:, attributes:)
      new(managed_app, phase, attributes).call
    end

    def initialize(managed_app, phase, attributes)
      @managed_app = managed_app
      @phase = phase.to_s
      @attributes = attributes
    end

    def call
      raise ArgumentError, "未知阶段：#{phase.inspect}" unless PHASES.include?(phase)

      phase == STARTED ? ingest_started : ingest_succeeded
    end

    private
      attr_reader :managed_app, :phase, :attributes

      def ingest_started
        # A deploy the panel itself started runs the app's own hooks too: its row already records
        # this attempt, and the panel (not the hook) knows how it ends.
        if (panel = panel_attempt)
          return { event: panel, changed: false }
        end

        # not a new deploy.
        if (open = open_attempt)
          return { event: open, changed: false }
        end

        { event: create(started_at: Time.current), changed: true }
      end

      def ingest_succeeded
        if (panel = panel_attempt)
          return { event: panel, changed: false }
        end

        if (open = open_attempt)
          open.update!(succeeded_at: Time.current, **carried_attributes)
          # Pause first: it is the guardrail, and a failure scheduling the watch must not skip it.
          pause_after_rollback
          DeployVerification.watch!(open)
          return { event: open, changed: true }
        end

        if (duplicate = recent_succeeded_duplicate)
          return { event: duplicate, changed: false }
        end

        # the report from pre was lost (or the pre-deploy hook was never configured at all).
        event = create(succeeded_at: Time.current)
        pause_after_rollback
        DeployVerification.watch!(event)
        { event:, changed: true }
      end

      # The same guardrail as a rollback from the panel (RunActionJob): one run from CI or a laptop
      # means the live release went wrong too, so the next pipeline run must not bring it straight back.
      def pause_after_rollback
        return unless attributes[:command] == "rollback"

        managed_app.pause_deploys!(user: nil, reason: I18n.t("guardrails.paused_after_rollback", locale: I18n.default_locale,
                                                                                                  version: attributes.fetch(:version)))
      end

      def open_attempt
        managed_app.deploy_events
                   .where(source: "hook")
                   .where(version: attributes.fetch(:version), succeeded_at: nil)
                   .where(started_at: CLAIM_WINDOW.ago..)
                   .order(created_at: :desc)
                   .first
      end

      # The panel row for this version that is still running, or finished just now (post-deploy
      # can land a moment after the CLI exits and RunActionJob closes the row).
      def panel_attempt
        managed_app.deploy_events
                   .where(source: "panel", version: attributes.fetch(:version))
                   .where(started_at: CLAIM_WINDOW.ago..)
                   .order(created_at: :desc)
                   .detect do |event|
                     event.finished_at.nil? || event.finished_at >= DUPLICATE_WINDOW.ago
                   end
      end

      def recent_succeeded_duplicate
        managed_app.deploy_events
                   .where(source: "hook")
                   .where(version: attributes.fetch(:version))
                   .where.not(succeeded_at: nil)
                   .order(created_at: :desc)
                   .first
                   .then { |event| event if event && event.succeeded_at >= DUPLICATE_WINDOW.ago }
      end

      def create(**timestamps)
        managed_app.deploy_events.create!(
          source: "hook", destination: managed_app.destination,
          **carried_attributes, **timestamps
        )
      end

      def carried_attributes
        { version: attributes.fetch(:version),
          performer: attributes[:performer],
          command: attributes[:command],
          recorded_at: attributes[:recorded_at] }
      end
  end
end

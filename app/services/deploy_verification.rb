# "The command succeeded" is not "the release is healthy". A while after a deploy or rollback
# succeeds (VerifyDeployJob), this looks back over [succeeded_at, now] using only what the panel
# already collected — observations, fired alerts, container metrics — and records a verdict on the
# DeployEvent: healthy, or suspicious with the reasons. Nothing here talks to a host.
# Notifying is left to the alerting pipeline: a "deploy_suspicious" rule picks the verdict up.
class DeployVerification
  DEFAULT_MINUTES = 10
  MINUTES = 1..240

  RUNNING = "running".freeze
  BAD_STATUSES = %w[restarting exited dead].freeze

  # A resource jump only counts with enough samples on both sides, and when it is large both
  # relatively and absolutely (a 1% -> 3% CPU blip is not news).
  MIN_SAMPLES = 3
  CPU_JUMP_POINTS = 30.0
  MEMORY_JUMP_RATIO = 1.5
  MEMORY_JUMP_BYTES = 100.megabytes

  # DEPLOY_VERIFY_MINUTES, like the panel's other deploy-time settings, is read from the
  # environment; a value that isn't a whole number in range falls back to the default.
  def self.window(env: ENV)
    minutes = Integer(env.fetch("DEPLOY_VERIFY_MINUTES", DEFAULT_MINUTES).to_s, 10, exception: false)
    (MINUTES.cover?(minutes) ? minutes : DEFAULT_MINUTES).minutes
  end

  # Called once a deploy/rollback is known to have succeeded. Earlier deploys still being watched
  # are superseded right away: their window now covers someone else's release.
  def self.watch!(event, now: Time.current)
    return if event.nil? || event.succeeded_at.nil?

    event.managed_app.deploy_events.where(verification: "watching").where.not(id: event.id)
         .update_all(verification: "superseded", verified_at: now, updated_at: now)
    event.update!(verification: "watching", verification_notes: [], verified_at: nil)
    VerifyDeployJob.set(wait: window).perform_later(event)
  end

  def self.call(...) = new(...).call

  def initialize(event, now: Time.current)
    @event = event
    @now = now
  end

  def call
    return unless event.verification == "watching"

    if superseded?
      event.update!(verification: "superseded", verified_at: now)
      return event
    end

    notes = host_notes + unstable_notes + alert_notes + resource_notes
    event.update!(verification: notes.empty? ? "healthy" : "suspicious", verification_notes: notes, verified_at: now)
    event
  end

  private
    attr_reader :event, :now

    def app = event.managed_app
    def since = event.succeeded_at

    def note(key, **args) = { "key" => key, "args" => args.transform_keys(&:to_s) }

    # A newer deploy of the same app has started (and not failed): the window isn't ours alone.
    def superseded?
      app.deploy_events.not_failed.where.not(id: event.id).where("created_at > ?", event.created_at).exists?
    end

    # (a) The latest round: every app host runs the deployed version, running and not unhealthy.
    def host_notes
      latest = Observation.latest_for(app).to_a
      return [ note("no_observations") ] if latest.empty?

      hosts = (app.cached_app_hosts + latest.map(&:host)).uniq
      hosts.filter_map do |host|
        rows = latest.select { |o| o.host == host }
        next note("unreachable", host:) if rows.empty? || rows.none?(&:reachable)

        ours = rows.select { |o| o.version == event.version && o.docker_status == RUNNING }
        if ours.empty?
          others = rows.select { |o| o.docker_status == RUNNING }.filter_map(&:version).uniq
          note("version_missing", host:, versions: others.join(", ").presence || "—")
        elsif ours.any? { |o| o.health == "unhealthy" }
          note("unhealthy", host:)
        end
      end
    end

    # (c) Rounds within the window that saw this version's containers restarting, stopped or unhealthy.
    def unstable_notes
      rows = Observation.where(managed_app: app, version: event.version, observed_at: since..now)
                        .where("docker_status IN (?) OR health = ?", BAD_STATUSES, "unhealthy")
                        .pluck(:host, :observed_at)
      return [] if rows.empty?

      [ note("unstable", count: rows.map(&:last).uniq.size, hosts: rows.map(&:first).uniq.sort.join(", ")) ]
    end

    # (b) Alerts on this app that fired during the window (verification's own rule excluded).
    def alert_notes
      AlertEvent.joins(:alert_rule).includes(:alert_rule)
                .where(managed_app: app, fired_at: since..now)
                .where.not(alert_rules: { condition: "deploy_suspicious" })
                .order(:fired_at).map do |alert|
        note("alert", rule: alert.alert_rule.name, message: alert.message(locale: I18n.default_locale))
      end
    end

    # (d) Average app-container CPU / memory in the window against the same length before the deploy.
    def resource_notes
      length = now - since
      started = event.started_at || since
      after = app_metrics.where(sampled_at: since..now)
      before = app_metrics.where(sampled_at: (started - length)...started)
      return [] if after.count < MIN_SAMPLES || before.count < MIN_SAMPLES

      notes = []
      cpu_before, cpu_after = before.average(:cpu_percent).to_f, after.average(:cpu_percent).to_f
      if cpu_after - cpu_before >= CPU_JUMP_POINTS && cpu_after >= cpu_before * 2
        notes << note("cpu_jump", before: cpu_before.round, after: cpu_after.round)
      end

      mem_before, mem_after = before.average(:mem_bytes).to_f, after.average(:mem_bytes).to_f
      if mem_before.positive? && mem_after >= mem_before * MEMORY_JUMP_RATIO && mem_after - mem_before >= MEMORY_JUMP_BYTES
        notes << note("memory_jump", before: mib(mem_before), after: mib(mem_after))
      end
      notes
    end

    def app_metrics = ContainerMetric.where(managed_app: app, kind: "app")

    def mib(bytes) = (bytes / 1.megabyte).round
end

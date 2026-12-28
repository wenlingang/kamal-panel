# Run an action.
class RunActionJob < ApplicationJob
  queue_as :actions

  # One action per app at a time. Two runs against the same app race each other (kamal's own
  # deploy lock only covers the lock-taking actions, and is only taken once kamal gets that far),
  # so a second one is refused with a message, like a held deploy lock, rather than queued behind
  # the first. Expires after the CLI timeout in case the process dies without releasing it.
  RUNNING_TTL = KamalCli::Invocation::DEFAULT_TIMEOUT + 5.minutes

  # The command recorded for a run that was refused before Kamal started (AutoDeploy retries those).
  NOT_RUN = "(未执行)"
  # The command recorded for a run that failed with an unexpected error (Kamal may have started).
  ERRORED = "(执行出错)"
  # Both markers are stored as-is and compared against (AutoDeploy), so they stay fixed strings;
  # the action page shows them translated through these keys (actions.show.command_markers).
  COMMAND_MARKERS = { NOT_RUN => "not_run", ERRORED => "errored" }.freeze

  def self.running_key(managed_app) = "run_action/running/#{managed_app.id}"

  def perform(audit_log_id)
    log = AuditLog.find(audit_log_id)
    app = log.managed_app
    action = Actions::Base.find(log.action_name).new(app, target_version: log.target_version,
                                                                target: log.target)
    started = Time.current

    return unless (claimed = claim_app(app, log, started))
    # Checked again at run time: a freeze or pause may have started while the deploy waited in the queue.
    if log.action_name == "deploy" && (reason = app.deploy_block_reason(locale: I18n.default_locale))
      return finish_blocked(log, started, reason)
    end
    # The config this deploy was queued (or approved) with: a later deploy adopting its own version's
    # config, or an edit, would otherwise make this one run something nobody asked for.
    if log.config_digest.present? && log.config_digest != app.run_config_digest
      return finish_blocked(log, started, I18n.t("guardrails.blocked.config_changed_in_queue", locale: I18n.default_locale))
    end
    return if action.class.requires_lock? && !lock_free?(app, log, started)

    # Opened only once the run really starts: an attempt the lock refused never happened, and its
    # audit row already says so.
    event = start_deploy_event(app, log, action, started)

    output = +""

    result = KamalCli::Invocation.new(app).run(action.cli_args) do |line|
      output << line << "\n"
      broadcast_line(log, line)
    end
    # A zero exit that did nothing is a failure: recorded as a success it would also mark the version
    # live and pause deploys.
    status = result[:status].zero? && action.refused?(result[:output]) ? 1 : result[:status]

    log.finish!(result: status.zero? ? "success" : "failure",
                command: "kamal #{action.cli_args.join(' ')}",
                output_digest: result[:output],
                duration_ms: ((Time.current - started) * 1000).round,
                # Read from the whole output, not the stored digest: the error may be in the part
                # the digest drops.
                diagnosis: (FailureDiagnosis.call(result[:output]) unless status.zero?))
    # Pause first: it is the guardrail, and nothing after it may skip it.
    pause_after_rollback(app, log) if status.zero?
    finish_deploy_event(event, success: status.zero?)
    follow_maintenance_mode(app, log) if status.zero?
    broadcast_result(log)

    # Do not take the command's exit code as the conclusion (spec 8.4): trigger burst polling and
    # confirm with a new Observation.
    PollCadence.mark_burst!(app)
    PollManagedAppJob.perform_later(app)
  rescue StandardError => e
    # Anything that escapes here (no SSH key, an unreadable config...) would otherwise leave the
    # audit row pending forever and the action page saying "running" forever. Close it as a
    # failure with the reason; no retry, since re-running a deploy action unasked is worse.
    # An unknown action name means the closed action set was bypassed: that stays loud.
    raise if log.nil? || e.is_a?(Actions::Base::UnknownAction)

    Rails.logger.error("[action] 执行出错：#{e.class}: #{e.message}")
    # Not NOT_RUN: Kamal may have started, so AutoDeploy must not take it for a refusal and retry it.
    if log.reload.result == "pending"
      finish_blocked(log, started || Time.current,
                     I18n.t("guardrails.blocked.run_error", locale: I18n.default_locale, error: e.message),
                     command: ERRORED)
    end
    finish_deploy_event(event, success: false) if event && event.reload.result == :running
  ensure
    release_app(app, log) if claimed
  end

  private
    # Kamal's maintenance mode means "this app is down on purpose": its alerts stay quiet until the
    # panel takes it live again.
    def follow_maintenance_mode(app, log)
      case log.action_name
      when "maintenance" then AlertSilence.start_maintenance!(app, log.user)
      when "live" then AlertSilence.end_maintenance!(app)
      end
    end

    # A rollback means the release that was live went wrong: further deploys wait until someone
    # resumes them, so the next pipeline run doesn't bring the bad version straight back.
    def pause_after_rollback(app, log)
      return unless log.action_name == "rollback"

      app.pause_deploys!(user: log.user, reason: I18n.t("guardrails.paused_after_rollback", locale: I18n.default_locale,
                                                                                            version: log.target_version.presence || "—"))
    end

    def start_deploy_event(app, log, action, started)
      return nil unless action.class.records_deploy_event?

      app.deploy_events.create!(
        source: "panel", version: log.target_version, destination: app.destination,
        performer: log.user.display_name, command: log.action_name,
        started_at: started, audit_log: log
      )
    end

    # The CLI's exit code decides the row's outcome, but not whether the version is running: that
    # is still for the next observation to confirm (observed_at, via the Reconciler).
    def finish_deploy_event(event, success:)
      return if event.nil?

      if success
        event.update!(succeeded_at: Time.current)
        begin
          DeployVerification.watch!(event)
        rescue StandardError => e
          # The deploy itself went through; a verification that can't be scheduled must not fail it.
          Rails.logger.error("[verify] 无法安排发布后验证：#{e.class}: #{e.message}")
        end
      else
        event.update!(failed_at: Time.current)
      end
      write_git_deployment(event)
    end

    # The result on GitHub / GitLab is a side record: failing to queue it must not fail the run.
    def write_git_deployment(event)
      WriteGitDeploymentJob.perform_later(event) if event.managed_app.git_connection&.write_deployments?
    rescue StandardError => e
      Rails.logger.error("[git deployment] 无法安排回写：#{e.class}: #{e.message}")
    end

    def claim_app(app, log, started)
      key = self.class.running_key(app)
      return true if Rails.cache.write(key, log.id, expires_in: RUNNING_TTL, unless_exist: true)

      finish_blocked(log, started, I18n.t("guardrails.blocked.another_action_running", locale: I18n.default_locale,
                                                                                    id: Rails.cache.read(key)))
      false
    end

    def release_app(app, log)
      key = self.class.running_key(app)
      Rails.cache.delete(key) if Rails.cache.read(key) == log.id
    end

    def lock_free?(app, log, started)
      lock = KamalLock.new(app).status

      if lock[:error]
        finish_blocked(log, started, I18n.t("guardrails.blocked.lock_unknown", locale: I18n.default_locale, error: lock[:error]))
        return false
      end

      if lock[:locked]
        finish_blocked(log, started, I18n.t("guardrails.blocked.lock_held", locale: I18n.default_locale, holder: lock[:details]))
        return false
      end

      true
    end

    def finish_blocked(log, started, message, command: NOT_RUN)
      broadcast_line(log, message)
      log.finish!(result: "failure", command:, output_digest: message,
                  duration_ms: ((Time.current - started) * 1000).round)
      broadcast_result(log)
    end

    # The page's status bar (#action-result) re-rendered in its final state, in the initiator's
    # language: the broadcast goes to everyone watching, but the initiator is who started it.
    def result_html(log)
      I18n.with_locale(log.user.locale.presence || I18n.default_locale) do
        ApplicationController.render(partial: "actions/run_status", locals: { log: })
      end
    end

    def broadcast_result(log)
      Turbo::StreamsChannel.broadcast_replace_to(
        "action_#{log.id}", target: "action-result", html: result_html(log)
      )
    rescue StandardError => e
      Rails.logger.error("[action] 终态广播失败: #{e.class}")
    end

    def broadcast_line(log, line)
      Turbo::StreamsChannel.broadcast_append_to(
        "action_#{log.id}", target: "action-output",
        html: ActionController::Base.helpers.tag.div(line, class: "output-line")
      )
    rescue StandardError => e
      # A delivery failure must not drag down the execution itself (lesson from plan 01 Task 12)
      Rails.logger.error("[action] 广播失败: #{e.class}")
    end
end

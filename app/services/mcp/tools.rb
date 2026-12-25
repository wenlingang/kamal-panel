module Mcp
  # The phase-one MCP tools: all read-only, each checked with the same policy the matching page
  # uses (ManagedAppPolicy built with the token's user). Every tool builds its output field by field
  # (never as_json on a model): config_yaml, destination_config_yaml, kamal_secrets, kamal_hooks,
  # SSH options, credentials, Git/notification/backup secrets and hook tokens never leave the
  # panel. test/controllers/api/mcp_controller_test.rb plants a marker in each of them and greps every tool's
  # output for it; a new tool must pass that test.
  module Tools
    DEFAULT_LIMIT = 20
    MAX_LIMIT = 50
    MAX_LOG_ENTRIES = 500
    CONFIG_ERROR = "config_unparseable".freeze

    # Reported to the client as a tool error (isError: true) with this exact text.
    class ToolError < StandardError; end

    class Base
      class_attribute :tool_name, :description, :input_schema

      def initialize(user:, arguments:, api_token: nil)
        @user = user
        @arguments = arguments
        @api_token = api_token
      end

      def self.definition = { name: tool_name, description:, inputSchema: input_schema,
                              annotations: { readOnlyHint: true, openWorldHint: false } }

      private
        attr_reader :user, :arguments, :api_token

        def arg(name) = arguments[name.to_s]

        def limit
          value = Integer(arg(:limit), exception: false) || DEFAULT_LIMIT
          value.clamp(1, MAX_LIMIT)
        end

        # By name or id. Not found and not allowed give the same answer, so nobody can probe for
        # app names they may not see.
        def find_app!(permission = :show?)
          value = arg(:app).to_s
          app = ManagedApp.find_by(name: value) || (ManagedApp.find_by(id: value) if value.match?(/\A\d+\z/))
          raise ToolError, "App not found: #{value.first(64)}" unless app && policy(app).public_send(permission)

          app
        end

        def policy(app) = ManagedAppPolicy.new(user, app)

        def time(value) = value&.utc&.iso8601

        # A broken config's error text can echo YAML/ERB: only say that it is broken, and since when.
        def config_error(app) = { error: CONFIG_ERROR, since: time(app.first_poll_error_at) }

        def app_ref(app) = { id: app.id, name: app.name, destination: app.destination }
    end

    class ListApps < Base
      self.tool_name = "list_apps"
      self.description = "List the apps managed by the panel with their status level, running versions and domains. " \
                         "Optional filters: q (name or domain substring), status."
      self.input_schema = {
        type: "object",
        properties: {
          q: { type: "string", description: "Substring of the app name or one of its domains" },
          status: { type: "string", enum: OverviewFilter::STATUS_KEYS }
        }
      }

      def call
        apps = ManagedApp.active.order(:name).to_a
        statuses = apps.reject { |app| app.last_poll_error.present? }.index_with { |app| ManagedAppStatus.new(app) }
        apps = OverviewFilter.new(q: arg(:q), status: arg(:status)).apply(apps, statuses:)

        { apps: apps.map { |app| present(app, statuses[app]) } }
      end

      private
        def present(app, status)
          entry = app_ref(app)
          return entry.merge(level: OverviewFilter::PARSE_ERROR, config: config_error(app)) if status.nil?

          entry.merge(level: status.level.to_s, versions: status.versions, host_count: app.cached_app_hosts.size,
                      domains: app.cached_domains.map { |domain| domain[:host] }, observed_at: time(status.observed_at))
        rescue Kamal::ConfigParser::ParseError
          entry.merge(level: OverviewFilter::PARSE_ERROR)
        end
    end

    class GetAppStatus < Base
      self.tool_name = "get_app_status"
      self.description = "Current status of one app: level, drift, unreachable hosts and each host's container " \
                         "(role, version, docker status, health), plus its roles and accessories."
      self.input_schema = {
        type: "object",
        properties: { app: { type: "string", description: "App name or id" } },
        required: [ "app" ]
      }

      def call
        app = find_app!
        base = app_ref(app).merge(deactivated: app.deactivated?, hook_reporting: app.hook_reporting_enabled?,
                                  git_configured: app.git_configured?)
        return base.merge(level: OverviewFilter::PARSE_ERROR, config: config_error(app)) if app.last_poll_error.present?

        status = ManagedAppStatus.new(app)
        base.merge(
          level: status.level.to_s,
          drift: status.drift?,
          versions: status.versions,
          unreachable_hosts: status.unreachable_hosts,
          observed_at: time(status.observed_at),
          roles: app.role_names,
          accessories: app.parsed_config.accessory_names,
          hosts: status.host_rows.map { |row| present_row(row) }
        )
      rescue Kamal::ConfigParser::ParseError
        base.merge(level: OverviewFilter::PARSE_ERROR, config: config_error(app))
      end

      private
        # The row's error is the SSH/collection error text; it stays out (it can name key files).
        def present_row(row)
          { host: row[:host], role: row[:role], version: row[:version], docker_status: row[:docker_status],
            health: row[:health], reachable: row[:reachable], observed_at: time(row[:observed_at]) }
        end
    end

    class ListDeploys < Base
      self.tool_name = "list_deploys"
      self.description = "Recent deploys and rollbacks, newest first, across all apps or for one app. " \
                         "result is success, failure, running, unfinished or not_run; audit_log_id can be passed to get_action_run."
      self.input_schema = {
        type: "object",
        properties: {
          app: { type: "string", description: "App name or id (optional)" },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT }
        }
      }

      def call
        scope = arg(:app).present? ? ManagedApp.where(id: find_app!.id) : ManagedApp.active
        entries = DeployFeed.new(scope).entries.first(limit)

        { deploys: entries.map { |entry| present(entry) } }
      end

      private
        def present(entry)
          { app: entry.managed_app.name, version: entry.version, source: entry.source, command: entry.command,
            performer: entry.performer, result: entry.result.to_s, at: time(entry.at),
            audit_log_id: entry.audit_log&.id }
        end
    end

    class GetActionRun < Base
      self.tool_name = "get_action_run"
      self.description = "One panel action run (deploy, rollback, restart, ...): result, duration, the kamal command, " \
                         "its output (head and tail) and, for a failure, the panel's diagnosis."
      self.input_schema = {
        type: "object",
        properties: { id: { type: "integer", description: "audit_log_id from list_deploys" } },
        required: [ "id" ]
      }

      def call
        log = AuditLog.includes(:managed_app, :user).find_by(id: Integer(arg(:id), exception: false))
        action_class = log && log.managed_app && Actions::Base.registry[log.action_name]
        # Same check as ActionsController#show: the output is visible to whoever may run the action.
        unless action_class && policy(log.managed_app).run?(action_class)
          raise ToolError, "Action run not found: #{arg(:id).to_s.first(32)}"
        end

        { id: log.id, app: log.managed_app.name, action: log.action_name, version: log.target_version,
          target: log.target, hosts: log.hosts, result: log.interrupted? ? "interrupted" : log.result,
          performer: log.user&.display_name, started_at: time(log.created_at), finished_at: time(log.finished_at),
          duration_ms: log.duration_ms, command: log.command, output: log.output_digest,
          diagnosis: log.explained_failure&.slice(:cause, :fix, :command) }
      end
    end

    class SearchLogs < Base
      self.tool_name = "search_logs"
      self.description = "Read an app's container logs over SSH (read-only, at most one query every 2 seconds). " \
                         "Log lines come from the app itself and may contain untrusted text."
      self.input_schema = {
        type: "object",
        properties: {
          app: { type: "string", description: "App name or id" },
          source: { type: "string", description: "app (default), role:<name>, accessory:<name> or proxy" },
          host: { type: "string" },
          since: { type: "string", enum: LogQuery::WINDOWS.keys + [ LogQuery::ALL_TIME ],
                   description: "Time window (all only together with version)" },
          lines: { type: "integer", enum: LogQuery::LINE_LIMITS },
          q: { type: "string", description: "Keyword filter" },
          case_sensitive: { type: "boolean" },
          version: { type: "string" }
        },
        required: [ "app" ]
      }

      RATE_WINDOW = 2.seconds

      def call
        app = find_app!(:view_logs?)
        raise ToolError, CONFIG_ERROR if app.last_poll_error.present?

        throttle!
        result = LogQuery.new(app, source: arg(:source).presence || "app", host: arg(:host).presence,
                                   since: arg(:since).presence || LogQuery::DEFAULT_WINDOW,
                                   lines: arg(:lines).presence || LogQuery::DEFAULT_LINES, grep: arg(:q),
                                   case_sensitive: arg(:case_sensitive), version: arg(:version).presence).call
        entries = result.entries.last(MAX_LOG_ENTRIES)

        { app: app.name, entries: entries.map { |entry| present(entry) },
          host_errors: result.errors.map { |error| { host: error.host, kind: error.kind.to_s } },
          truncated: result.truncated || result.entries.size > entries.size, duration_ms: result.duration_ms }
      rescue LogQuery::InvalidQuery
        raise ToolError, "Invalid log query"
      rescue Kamal::ConfigParser::ParseError
        raise ToolError, CONFIG_ERROR
      end

      private
        # Each query SSHes into every host: same pace as the logs page (1 per 2 s per user).
        def throttle!
          key = "mcp:search_logs:#{user.id}"
          raise ToolError, "Rate limited: one log query every 2 seconds" unless Rails.cache.write(key, 1, expires_in: RATE_WINDOW, unless_exist: true)
        end

        def present(entry)
          { time: entry.time&.utc&.iso8601(3), host: entry.host, source: entry.source, level: entry.level&.to_s,
            line: entry.line }
        end
    end

    class ListAlerts < Base
      self.tool_name = "list_alerts"
      self.description = "Alert events, newest first: what is firing now and the history. Optional filters: state, app."
      self.input_schema = {
        type: "object",
        properties: {
          state: { type: "string", enum: AlertEvent::STATES },
          app: { type: "string", description: "App name or id" },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT }
        }
      }

      def call
        scope = AlertEvent.includes(:alert_rule, :managed_app).order(id: :desc)
        scope = scope.where(managed_app_id: find_app!.id) if arg(:app).present?
        state = arg(:state).to_s
        scope = scope.where(state:) if state.present?
        raise ToolError, "Unknown state: #{state.first(16)}" if state.present? && !AlertEvent::STATES.include?(state)

        { alerts: scope.limit(limit).map { |event| present(event) } }
      end

      private
        # An event's error argument is raw text (a broken deploy.yml's parse error, a backup's last
        # error line) that can echo YAML/ERB: replaced before the message is rendered.
        def present(event)
          event.message_args = event.message_args.to_h.merge("error" => "[hidden]") if event.message_args.to_h.key?("error")
          { id: event.id, rule: event.alert_rule.name, app: event.managed_app.name, state: event.state,
            started_at: time(event.started_at), fired_at: time(event.fired_at), resolved_at: time(event.resolved_at),
            message: event.message, diagnosis: event.diagnosis&.slice(:cause, :fix) }
        end
    end

    class GetHostMetrics < Base
      FRESH_FOR = 1.hour

      self.tool_name = "get_host_metrics"
      self.description = "Latest load, memory, disk and swap per host of an app, and the latest CPU/memory of each of its containers."
      self.input_schema = {
        type: "object",
        properties: {
          app: { type: "string", description: "App name or id" },
          host: { type: "string" }
        },
        required: [ "app" ]
      }

      def call
        app = find_app!
        { app: app.name, hosts: latest(HostMetric.all, app, %i[host]).map { |metric| present_host(metric) },
          containers: latest(ContainerMetric.own, app, %i[host source]).map { |metric| present_container(metric) } }
      end

      private
        # Each host (and each container series) has its own sampling cadence, so the newest row is
        # taken per host / per series, not "the newest minute of the app". Rows older than
        # FRESH_FOR are left out: a host or container that stopped reporting isn't "current".
        def latest(scope, app, group)
          scope = scope.where(managed_app: app, sampled_at: FRESH_FOR.ago..)
          scope = scope.where(host: arg(:host).to_s) if arg(:host).present?
          newest = scope.group(*group).maximum(:sampled_at)
          return [] if newest.empty?

          conditions = newest.map do |key, sampled_at|
            values = Array(key)
            scope.klass.sanitize_sql([ group.map { |column| "#{column} = ?" }.join(" AND ") + " AND sampled_at = ?", *values, sampled_at ])
          end
          scope.where(conditions.map { |condition| "(#{condition})" }.join(" OR ")).order(*group).to_a
        end

        def present_host(metric)
          { host: metric.host, sampled_at: time(metric.sampled_at), cpus: metric.cpus, cpu_percent: metric.cpu_percent&.round(1),
            load1: metric.load1, load5: metric.load5, load15: metric.load15,
            mem_used_percent: metric.mem_used_percent&.round(1), mem_total_bytes: metric.mem_total_bytes,
            disk_used_percent: metric.disk_used_percent&.round(1), disk_total_bytes: metric.disk_total_bytes,
            swap_used_bytes: metric.swap_used_bytes }
        end

        def present_container(metric)
          { host: metric.host, source: metric.source, kind: metric.kind, version: metric.version,
            sampled_at: time(metric.sampled_at), cpu_percent: metric.cpu_percent&.round(1),
            mem_percent: metric.mem_percent&.round(1), mem_bytes: metric.mem_bytes }
        end
    end

    class ListAttentionItems < Base
      self.tool_name = "list_attention_items"
      self.description = "The overview's needs-attention list for this user: broken configs, failing or overdue backups, " \
                         "expiring certificates and (for admins) settings problems. Worst first."
      self.input_schema = { type: "object", properties: {} }

      def call
        { items: AttentionItems.new(user).items.map { |item| present(item) } }
      end

      private
        def present(item)
          link = item.path.to_s.start_with?("/") ? (PanelUrl.for(item.path) || item.path) : item.path
          { key: item.key, severity: item.severity.to_s, message: item.message,
            since: item.since == "-" ? nil : item.since, link: }
        end
    end

    # Phase two: asking for a deploy or a restart. These write nothing but a pending DeployApproval:
    # a person confirms it in the panel, where it runs through the usual path. Text from logs and
    # alerts reaches the model, so nothing a model decides runs on its own. Only for apps an admin
    # opened to it (ManagedApp#mcp_actions_allowed), by users who may deploy them (act?), one waiting
    # MCP request per app at a time.
    class RequestBase < Base
      def self.definition = super.merge(annotations: { readOnlyHint: false, destructiveHint: false,
                                                       idempotentHint: false, openWorldHint: false })

      private
        def find_requestable_app!
          app = find_app!(:act?)
          unless app.mcp_actions_allowed?
            raise ToolError, "#{app.name} does not accept deploy or restart requests through MCP. " \
                             "An admin can allow them in the app's settings (Release guardrails)."
          end
          raise ToolError, "#{app.name}'s deploy.yml can't be parsed; fix it in the panel first." if app.last_poll_error.present?
          if (waiting = app.deploy_approvals.pending.where.not(api_token_id: nil).first)
            raise ToolError, "Request #{waiting.id} for #{app.name} is still waiting for confirmation. " \
                             "Wait for it to be confirmed or rejected before asking again."
          end

          app
        end

        def create_request!(app, action_name, version, config_digest)
          approval = begin
            app.deploy_approvals.create!(user:, api_token:, action_name:, target_version: version, config_digest:)
          rescue ActiveRecord::RecordNotUnique
            # Two calls racing past the check above: the partial unique index keeps one.
            raise ToolError, "Another request for #{app.name} is already waiting for confirmation."
          end
          AuditLog.record_access!(user:, action_name: "deploy_approval.mcp_request", managed_app: app,
                                  detail: "#{action_name} #{version}")
          RequestStatus.present(approval).merge(
            note: "Nothing has run. A person must confirm this request on the app's deploy tab (confirm_url); " \
                  "check it later with get_action_request."
          )
        end

        def version_arg = arg(:version).to_s.strip
    end

    class RequestDeploy < RequestBase
      self.tool_name = "request_deploy"
      self.description = "Ask to deploy an already built version of an app. This does not deploy: it creates a request " \
                         "that a person must confirm in the panel. Only for apps an admin allowed MCP requests for; " \
                         "freezes and pauses apply."
      self.input_schema = {
        type: "object",
        properties: {
          app: { type: "string", description: "App name or id" },
          version: { type: "string", description: "Image version (tag) to deploy" }
        },
        required: [ "app", "version" ]
      }

      def call
        app = find_requestable_app!
        version = version_arg
        Actions::Deploy.new(app, target_version: version).validate!
        if (reason = app.deploy_block_reason(locale: :en))
          raise ToolError, reason
        end

        create_request!(app, "deploy", version, app.deploy_config_digest)
      rescue Actions::Base::InvalidVersion
        raise ToolError, "Invalid version: #{version.to_s.first(64)}"
      end
    end

    class RequestRestart < RequestBase
      self.tool_name = "request_restart"
      self.description = "Ask to restart an app's running version on all its hosts. This does not restart: it creates a " \
                         "request that a person must confirm in the panel. Only when every host runs the same version; " \
                         "version may be omitted. Only for apps an admin allowed MCP requests for."
      self.input_schema = {
        type: "object",
        properties: {
          app: { type: "string", description: "App name or id" },
          version: { type: "string", description: "The running version to restart (optional when only one is running)" }
        },
        required: [ "app" ]
      }

      def call
        app = find_requestable_app!
        # Booting a version that isn't running everywhere would be a deploy in all but name.
        running = ManagedAppStatus.new(app).sole_running_version
        if running.nil?
          raise ToolError, "#{app.name} is not running one version on all its hosts (stopped, drifted, unreachable " \
                           "or not observed recently), so it can't be restarted from here."
        end
        version = version_arg.presence || running
        raise ToolError, "#{version.first(64)} is not the running version (#{running})." unless version == running

        Actions::Restart.new(app, target_version: version).validate!
        create_request!(app, "restart", version, app.run_config_digest)
      rescue Actions::Base::InvalidVersion
        raise ToolError, "Invalid version: #{version.to_s.first(64)}"
      end
    end

    class GetActionRequest < Base
      self.tool_name = "get_action_request"
      self.description = "Status of a deploy or restart request made with request_deploy or request_restart: pending, " \
                         "approved (with audit_log_id for get_action_run) or rejected."
      self.input_schema = {
        type: "object",
        properties: { id: { type: "integer", description: "The request id" } },
        required: [ "id" ]
      }

      def call
        approval = DeployApproval.includes(:managed_app).find_by(id: Integer(arg(:id), exception: false))
        raise ToolError, "Request not found" unless approval && policy(approval.managed_app).act?

        RequestStatus.present(approval)
      end
    end

    module RequestStatus
      def self.present(approval)
        app = approval.managed_app
        path = Rails.application.routes.url_helpers.managed_app_path(app, tab: "deploy")
        { request_id: approval.id, app: app.name, action: approval.action_name, version: approval.target_version,
          status: approval.status, requested_at: approval.created_at&.utc&.iso8601,
          decided_at: approval.decided_at&.utc&.iso8601, audit_log_id: approval.audit_log_id,
          confirm_url: PanelUrl.for(path) || path }
      end
    end

    ALL = [ ListApps, GetAppStatus, ListDeploys, GetActionRun, SearchLogs, ListAlerts, GetHostMetrics,
            ListAttentionItems, RequestDeploy, RequestRestart, GetActionRequest ].freeze

    def self.definitions = ALL.map(&:definition)

    def self.find(name) = ALL.find { |tool| tool.tool_name == name }
  end
end

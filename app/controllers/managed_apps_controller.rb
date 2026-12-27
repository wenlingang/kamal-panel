class ManagedAppsController < ApplicationController
  # The detail page's tabs, server-rendered from ?tab=. The logs tab only for people who may read
  # this app's logs (view_logs?); for anyone else ?tab=logs falls back to the overview.
  TABS = %w[overview deploy logs metrics actions backups history].freeze

  # Where the source lives and how CI tags images: anyone who may edit the app may set these. Which
  # Git connection (token) it reads through is an admin choice, like credentials.
  GIT_FIELDS = %i[ repository git_branch version_format ].freeze
  # Members may still rename the app and pick the branch/version format the deploy tab lists.
  MEMBER_FIELDS = %i[ name git_branch version_format ].freeze
  # Admin only (ManagedAppPolicy#configure?): these run as code on the panel host or widen what the
  # admin's credentials reach.
  CONFIG_FIELDS = %i[ config_yaml destination_config_yaml kamal_secrets kamal_hooks repository
                      public_status public_name ].freeze
  # Admin only (same check as credentials): applying the repository's config lets whoever can push
  # to it submit deploy.yml, which runs code on the panel host.
  GIT_CONFIG_FIELDS = %i[ config_path config_from_git ].freeze
  # Write-only: the edit form never shows them, so a blank submit means "keep", not "erase". Erasing
  # takes the explicit clear_<field> checkbox.
  WRITE_ONLY_FIELDS = %i[ kamal_secrets kamal_hooks ].freeze

  authorize :create_app, on: ManagedApp, only: %i[ new create ]

  before_action :set_managed_app, only: %i[ edit update ]
  before_action :set_managed_app_for_lifecycle, only: %i[ deactivate reactivate ]

  # The app list was folded into the overview (which also lists deactivated apps); the old address
  # stays as a permanent redirect so bookmarks and links keep working.
  def index
    redirect_to overview_path, status: :moved_permanently
  end

  def show
    @managed_app = ManagedApp.find(params[:id])
    @tab = params[:tab].presence_in(TABS) || TABS.first
    @tab = TABS.first unless visible_tabs.include?(@tab)

    PollCadence.mark_viewed!(@managed_app)
  end

  def new
    @managed_app = ManagedApp.new
  end

  def create
    @managed_app = ManagedApp.new(create_params)

    if @managed_app.save
      redirect_to @managed_app, notice: t("flash.app.onboarded", name: @managed_app.service)
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    # Compared after casting, so a checkbox's "1" against a stored true isn't counted as a change.
    changed = update_params.keys.select do |key|
      @managed_app.send(key) != ManagedApp.type_for_attribute(key).cast(update_params[key])
    end
    secrets_before = @managed_app.kamal_secrets
    @managed_app.assign_attributes(update_params)
    @managed_app.kamal_secret_edits = secret_edits if secret_edits
    changed |= [ "kamal_secrets" ] if @managed_app.kamal_secrets != secrets_before

    if @managed_app.save
      clear_poll_error_if_config_changed(changed)
      # Permission changes must leave a trace. detail records only field and variable names —
      # recording values would write the secret into the audit table.
      AuditLog.record_access!(user: Current.user, action_name: "app.update",
                              managed_app: @managed_app,
                              detail_key: "app.update_fields",
                              detail_args: { "fields" => audit_fields(changed) })
      notice = changed.include?("kamal_secrets") ? "flash.app.updated_secrets" : "flash.app.updated"
      redirect_to @managed_app, notice: t(notice, name: @managed_app.name)
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def deactivate
    @managed_app.deactivate!
    AuditLog.record_access!(user: Current.user, action_name: "app.deactivate",
                            managed_app: @managed_app, detail: @managed_app.name)
    redirect_to @managed_app, notice: t("flash.app.deactivated", name: @managed_app.name)
  end

  def reactivate
    @managed_app.reactivate!
    AuditLog.record_access!(user: Current.user, action_name: "app.reactivate",
                            managed_app: @managed_app, detail: @managed_app.name)
    redirect_to edit_managed_app_path(@managed_app),
                notice: t("flash.app.reactivated", name: @managed_app.name)
  end

  private
    def visible_tabs
      TABS.select { |tab| tab != "logs" || policy_for(@managed_app).view_logs? }
    end
    helper_method :visible_tabs

    def set_managed_app
      @managed_app = ManagedApp.find(params[:id])
      require_permission!(:act, @managed_app)
    end

    def set_managed_app_for_lifecycle
      @managed_app = ManagedApp.find(params[:id])
      require_permission!(:deactivate, @managed_app)
    end

    def create_params
      params.expect(managed_app: [ :name, :config_yaml, :destination, :destination_config_yaml,
                                   :kamal_secrets, :kamal_hooks,
                                   :ssh_credential_id, :registry_credential_id,
                                   :git_connection_id, :public_status, :public_name, *GIT_FIELDS,
                                   *GIT_CONFIG_FIELDS, :require_deploy_approval, :mcp_actions_allowed,
                                   :auto_deploy_enabled ])
    end

    def update_params
      permitted = MEMBER_FIELDS.dup
      permitted += CONFIG_FIELDS if configure?
      permitted += [ :ssh_credential_id, :registry_credential_id, :git_connection_id, *GIT_CONFIG_FIELDS ] if assign_credentials?
      # A second person for deploys is an admin decision: the developer it constrains can't lift it.
      # So is opening the app to MCP deploy and restart requests, and deploying without anyone pressing.
      permitted += [ :require_deploy_approval, :mcp_actions_allowed, :auto_deploy_enabled ] if Current.user.admin?

      @update_params ||= params.expect(managed_app: permitted).tap do |attrs|
        # The clear checkboxes come outside managed_app[...], so they need the same gate.
        (WRITE_ONLY_FIELDS & permitted).each do |field|
          next if attrs[field].present?

          if params["clear_#{field}"] == "1"
            attrs[field] = nil
          else
            attrs.delete(field)
          end
        end
      end
    end

    # Per-variable .kamal/secrets edits (admin, edit form only). Ignored when the whole text is
    # replaced or cleared in the same submit: that already says what the file should be.
    def secret_edits
      return @secret_edits if defined?(@secret_edits)
      return @secret_edits = nil unless configure? && params[:secret_edits].present?
      return @secret_edits = nil if update_params.key?(:kamal_secrets)

      raw = params.expect(secret_edits: [ set: {}, delete: [], add: [ [ :name, :value ] ] ])
      set = raw[:set].to_h
      Array(raw[:add]).each do |row|
        name = row[:name].to_s.strip
        set[name] = row[:value] if name.present?
      end
      @secret_edits = { set:, delete: Array(raw[:delete]) }
    end

    # Field names for the audit row; for .kamal/secrets also which variables were added (+),
    # replaced (~) or removed (-), never their values.
    def audit_fields(changed)
      changes = @managed_app.kamal_secret_changes
      changed.map(&:to_s).map do |field|
        next field unless field == "kamal_secrets" && changes

        marks = changes[:added].map { "+#{_1}" } + changes[:changed].map { "~#{_1}" } + changes[:removed].map { "-#{_1}" }
        marks.any? ? "kamal_secrets(#{marks.join(' ')})" : field
      end
    end

    def assign_credentials?
      policy_for(@managed_app).assign_credentials?
    end
    helper_method :assign_credentials?

    def configure?
      policy_for(@managed_app).configure?
    end
    helper_method :configure?

    # blames the new config until the next collection round. If the new config is also broken, the
    # next round will record it again.
    def clear_poll_error_if_config_changed(changed)
      return if (changed & %w[config_yaml destination_config_yaml]).empty?
      return if @managed_app.last_poll_error.nil?

      @managed_app.update_columns(last_poll_error: nil, last_poll_error_at: nil,
                                  first_poll_error_at: nil)
    end
end

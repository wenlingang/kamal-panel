# One ManagedApp = one deploy.yml + one destination (spec 5.5).
class ManagedApp < ApplicationRecord
  belongs_to :ssh_credential, class_name: "Credential", optional: true
  belongs_to :registry_credential, optional: true
  # Read-only access to the app's source repository (spec 6): commit info, CI status, compare links.
  belongs_to :git_connection, optional: true
  has_many :app_memberships, dependent: :destroy
  has_many :members, through: :app_memberships, source: :user
  has_many :deploy_events, dependent: :destroy
  has_many :alert_rules, dependent: :destroy
  has_many :alert_events, dependent: :destroy
  has_many :container_metrics, dependent: :delete_all
  has_many :host_metrics, dependent: :delete_all
  has_many :backup_plans, dependent: :destroy
  has_many :backup_runs, dependent: :destroy
  has_many :deploy_freezes, dependent: :destroy
  has_many :deploy_approvals, dependent: :destroy
  has_many :config_versions, dependent: :delete_all
  belongs_to :deploys_paused_by, class_name: "User", optional: true
  # Who AutoDeploy's deploys run as: the admin who last turned it on.
  belongs_to :auto_deploy_by, class_name: "User", optional: true

  before_save :reset_auto_deploy, if: :auto_deploy_enabled_changed?
  after_save :reject_auto_deploy_requests, if: -> { saved_change_to_auto_deploy_enabled? && !auto_deploy_enabled? }

  # Config history (ConfigVersion): who changed the panel-side config and how. Callers that are
  # not a plain edit say so before saving (RepoConfigAdoption: "git", a restore: "restore").
  attr_accessor :config_version_source, :config_version_restored_from, :config_version_user
  after_create :record_first_config_version
  after_update :record_config_version, if: -> { config_history_changes.any? }

  scope :active, -> { where(deactivated_at: nil) }

  validates :destination, format: {
    with: Kamal::ConfigParser::DESTINATION_FORMAT,
    message: :invalid_format
  }, allow_blank: true

  validates :name, presence: true, uniqueness: true
  validates :config_yaml, presence: true
  # The anonymous /status page would otherwise show the internal name (often an environment or a
  # customer). Checked only when going public or editing the name, so apps made public before this
  # rule keep saving from jobs.
  normalizes :public_name, with: ->(value) { value.strip.presence }
  validates :public_name, presence: { message: :required_when_public },
                          if: -> { public_status? && (will_save_change_to_public_status? || will_save_change_to_public_name?) }
  validate :config_yaml_must_parse
  validate :accessory_ports_must_be_bound
  validate :ssh_credential_must_be_valid
  validate :kamal_hooks_must_be_valid
  validate :registry_secret_must_not_collide
  validate :kamal_secret_edits_must_be_valid

  # How CI tags the image, i.e. what `--version` the panel passes. Kamal's own default is the full
  # git sha, hence the default here.
  VERSION_FORMATS = %w[sha short_sha tag].freeze
  SHORT_SHA_LENGTH = 7

  validates :version_format, inclusion: { in: VERSION_FORMATS }
  # "owner/repo" on GitHub and Gitee, "group/subgroup/project" on GitLab. Path segments only, and none made of
  # dots alone: the value is interpolated into API and web URLs, where ".." would climb out.
  validates :repository, format: { with: %r{\A(?:(?!\.+/)[\w.-]+/)+(?!\.+\z)[\w.-]+\z}, message: :invalid_format },
                         allow_blank: true
  validates :repository, presence: true, if: :git_connection
  # Where deploy.yml lives in the repository: a relative .yml path, no segment made of dots alone.
  validates :config_path, format: { with: %r{\A(?:(?!\.+/)[\w.-]+/)*[\w-][\w.-]*\.ya?ml\z}, message: :invalid_format }
  validates :git_branch, format: { with: %r{\A[\w.][\w./-]*\z}, message: :invalid_format }, allow_blank: true

  # All call sites of run_hook in Kamal 2.13.0 (lib/kamal/cli/**).
  KAMAL_HOOK_NAMES = %w[
    docker-setup pre-build pre-connect pre-deploy post-deploy
    pre-app-boot post-app-boot pre-app-remove post-app-remove pre-proxy-reboot post-proxy-reboot
  ].freeze

  # The panel never touches the source code, so apart from it writing these two into the temp
  # directory itself, there is no other way to make them reachable.
  encrypts :kamal_secrets
  encrypts :kamal_hooks

  # Per-variable edits of .kamal/secrets from the edit form ({ set: { NAME => value }, delete: [NAME] }),
  # applied to the saved text so its comments and `$(...)` lines stay as written. What changed (names
  # only) is kept for the audit row.
  attr_reader :kamal_secret_changes

  def kamal_secret_edits=(edits)
    result = KamalSecretsText.new(kamal_secrets).apply(set: edits[:set] || {}, delete: edits[:delete] || [],
                                                       add: edits[:add] || [])
    @kamal_secret_edit_errors = result.errors
    @kamal_secret_changes = result.to_h.slice(:added, :changed, :removed)
    touched = result.added.any? || result.changed.any? || result.removed.any?
    # Nothing to change: keep the stored text byte for byte (no line-ending rewrite, no audit row).
    self.kamal_secrets = result.text.presence if result.errors.empty? && touched
  end

  # Variable names in the saved .kamal/secrets (never values). The stored text, not the assigned one:
  # after a failed save the form must not list an unsaved edit as if it were kept.
  def kamal_secret_names = KamalSecretsText.new(kamal_secrets_in_database).names

  # Names deploy.yml reads from .kamal/secrets that the saved text doesn't define; the registry
  # password env is left out when the panel writes it from a registry credential. Empty when
  # deploy.yml doesn't parse (the form reports that on its own).
  def missing_kamal_secret_names
    referenced = parsed_config.secret_names
    referenced -= [ parsed_config.registry_password_env ] if registry_credential
    referenced - kamal_secret_names
  rescue Kamal::ConfigParser::ParseError
    []
  end

  def deactivated? = deactivated_at.present?

  # Turning auto deploy on makes the current user the one its deploys run as and starts from the
  # current newest commit; turning it off forgets both.
  def reset_auto_deploy
    self.auto_deploy_by = (Current.user if auto_deploy_enabled?)
    self.auto_deploy_version = nil
    self.auto_deploy_status = nil
    self.auto_deploy_detail = nil
    self.auto_deploy_checked_at = nil
    self.auto_deploy_audit_log_id = nil
  end

  # What it asked for while on is withdrawn when it's turned off, so turning it on again doesn't
  # revive an old request.
  def reject_auto_deploy_requests
    now = Time.current
    deploy_approvals.pending.where(auto_deploy: true).update_all(status: "rejected", decided_at: now, updated_at: now)
  end
  private :reset_auto_deploy, :reject_auto_deploy_requests

  # Deactivating and releasing credentials must live and die together: only nulling without
  # deactivating would leave the app still being collected but without a key;
  def deactivate!
    transaction do
      update!(deactivated_at: Time.current, ssh_credential: nil, registry_credential: nil)
    end
  end

  # key, rather than quietly recovering a reference that may already have been deleted.
  def reactivate! = update!(deactivated_at: nil)

  # {"pre-connect" => "#!/bin/sh\n..."}. What is done here is "be tolerant on the reading side":
  # when the content is corrupt
  def kamal_hooks_scripts
    parsed = JSON.parse(kamal_hooks.to_s)
    return {} unless parsed.is_a?(Hash)

    parsed.select { |name, body| KAMAL_HOOK_NAMES.include?(name) && body.is_a?(String) && body.present? }
  rescue JSON::ParserError
    {}
  end

  # The report token is stored as a digest only (spec 03 §3).
  def regenerate_hook_token!
    token = SecureRandom.urlsafe_base64(32)
    update_columns(hook_token_digest: self.class.hook_token_digest_for(token), updated_at: Time.current)
    token
  end

  def hook_reporting_enabled? = hook_token_digest.present?

  def git_configured? = git_connection.present? && repository.present?

  def git_client = (git_connection.client_for(repository) if git_configured?)

  # Kamal's own naming: config/deploy.yml + destination "production" -> config/deploy.production.yml.
  def destination_config_path
    return nil if destination.blank?

    ext = File.extname(config_path)
    name = "#{File.basename(config_path, ext)}.#{destination}#{ext}"
    dir = File.dirname(config_path)
    dir == "." ? name : "#{dir}/#{name}"
  end

  # The image tag CI would have pushed for this commit / tag.
  def version_for(sha: nil, tag: nil)
    case version_format
    when "tag"       then tag
    when "short_sha" then sha.to_s[0, SHORT_SHA_LENGTH]
    else sha
    end
  end

  def reject_hook!(message)
    update_columns(last_hook_rejection: message.to_s.truncate(500),
                   last_hook_rejection_at: Time.current)
  end

  def deploys_paused? = deploys_paused_at.present?

  # Called after a successful rollback: the version just rolled away from shouldn't come back with
  # the next pipeline run before someone has looked at what went wrong.
  def pause_deploys!(user:, reason:)
    update_columns(deploys_paused_at: Time.current, deploys_paused_reason: reason.to_s.truncate(255),
                   deploys_paused_by_id: user&.id)
  end

  def resume_deploys!
    update_columns(deploys_paused_at: nil, deploys_paused_reason: nil, deploys_paused_by_id: nil)
  end

  # Why a version-changing deploy of this app is refused right now, or nil when it is allowed.
  # Checked by the panel's deploy paths and by GET /api/deploy_gate (the pre-deploy hook).
  # Everything besides the version that decides what a deploy does. With config_from_git the
  # deploy.yml itself comes from the repository at the version, so the source (which repository,
  # which file) is bound instead of the stored copy.
  def deploy_config_digest
    parts = deploy_config_source
    parts += [ config_yaml, destination_config_yaml ] unless config_from_git? && git_configured?
    config_hmac(parts)
  end

  # Everything a queued deploy will run with, the stored deploy.yml included even when it comes from
  # Git (it was adopted when the deploy was queued). RunActionJob compares it with the one taken at
  # queue time: another deploy's adoption or an edit in between means this one would run something
  # nobody asked for.
  def run_config_digest = config_hmac(deploy_config_source + [ config_yaml, destination_config_yaml ])

  def deploy_block_reason(locale: I18n.locale, now: Time.current)
    if (freeze = DeployFreeze.active_for(self, now))
      key = freeze.ends_at ? "guardrails.blocked.frozen_until" : "guardrails.blocked.frozen"
      I18n.t(key, locale:, reason: freeze.reason.presence || "—",
                  time: freeze.ends_at&.strftime("%Y-%m-%d %H:%M"))
    elsif deploys_paused?
      I18n.t("guardrails.blocked.paused", locale:, reason: deploys_paused_reason.presence || "—")
    end
  end

  def self.hook_token_digest_for(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  def self.find_by_hook_token(token)
    return nil if token.blank?

    # A deactivated app has released its credentials; a leaked token of it must not keep writing
    # deploy events or answering the deploy gate.
    active.find_by(hook_token_digest: hook_token_digest_for(token))
  end

  def parsed_config
    @parsed_config ||= Kamal::ConfigParser.call(
      yaml: config_yaml,
      destination: destination,
      destination_yaml: destination_config_yaml
    )
  end

  def service
    parsed_config.service
  end

  def app_hosts
    parsed_config.app_hosts
  end

  def role_names
    parsed_config.role_names
  end

  def cached_app_hosts
    Rails.cache.fetch(app_hosts_cache_key) { app_hosts }
  end

  def domains
    parsed_config.domains
  end

  # For pages that list many apps (overview cards, search). Same key scheme as cached_app_hosts, but
  # with an expiry: a parse result cached before the parser emitted proxy settings would otherwise
  # pin an empty list.
  def cached_domains
    Rails.cache.fetch(app_hosts_cache_key.sub("/app_hosts/", "/domains/"), expires_in: 10.minutes) { domains }
  end

  # invalidate, otherwise the old parse result would be used to connect to the new machine.
  def config_yaml=(value)
    @parsed_config = nil
    super
  end

  def destination_config_yaml=(value)
    @parsed_config = nil
    super
  end

  def destination=(value)
    @parsed_config = nil
    super
  end

  def reload(*)
    @parsed_config = nil
    super
  end

  private
    def deploy_config_source
      [ destination, kamal_hooks, kamal_secrets, config_from_git?, git_connection_id, repository, config_path ]
    end

    # Keyed, not a bare SHA256: the digests sit in the database, and a plain hash of the secrets
    # would let anyone who can read it test guesses offline.
    # A blank textarea submits "" where the column held nil, and browsers send CRLF where Git gave
    # LF: neither is a change worth a version.
    def config_history_changes
      ConfigVersion::FIELDS.select do |field|
        saved_change_to_attribute?(field) &&
          ConfigVersion.normalize(attribute_before_last_save(field)) != ConfigVersion.normalize(public_send(field))
      end
    end

    def record_first_config_version
      ConfigVersion.record!(self, user: config_version_user || Current.user, source: "initial", changed: [])
    end

    def record_config_version
      baseline = ConfigVersion.attributes_for(**ConfigVersion::FIELDS.to_h { |field| [ field.to_sym, attribute_before_last_save(field) ] })
      ConfigVersion.record!(self, user: config_version_user || Current.user, source: config_version_source || "edit",
                                  changed: config_history_changes, baseline:,
                                  restored_from: config_version_restored_from)
    ensure
      self.config_version_source = self.config_version_restored_from = self.config_version_user = nil
    end

    def config_hmac(parts)
      key = Rails.application.key_generator.generate_key("kamal-panel/deploy-config-digest", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, parts.map(&:to_s).to_json)
    end

    def config_yaml_must_parse
      return if config_yaml.blank?
      return if errors[:destination].any? # destination is already invalid; no need to trigger another parse

      parsed_config
    rescue Kamal::ConfigParser::ParseError => e
      # (persisted column); content like that in design 13 §2.1 is always kept as-is. Only the
      # prefix is translated here: the reason arrives already translated from Kamal::ConfigParser.
      errors.add(:config_yaml, :unparseable, reason: e.message)
    end

    # Only when the config itself changes: an app saved before Kamal 2.13 may still hold such a port,
    # and editing its name or key must keep working. The page and the attention list name it instead.
    def accessory_ports_must_be_bound
      # Normalized like the config history: the form submits CRLF and "" where Git gave LF and nil.
      return unless new_record? || %w[config_yaml destination_config_yaml destination].any? do |field|
        ConfigVersion.normalize(attribute_in_database(field)) != ConfigVersion.normalize(public_send(field))
      end
      return if config_yaml.blank? || errors[:config_yaml].any? || errors[:destination].any?

      parsed_config.unbound_accessory_ports.each do |unbound|
        errors.add(:config_yaml, :accessory_port_unbound, accessory: unbound[:accessory], port: unbound[:port])
      end
    end

    def ssh_credential_must_be_valid
      return if ssh_credential.nil?
      return if ssh_credential.valid?

      errors.add(:ssh_credential, :invalid_key,
                 reason: ssh_credential.errors[:value].join(I18n.t("common.error_separator")))
    end

    def kamal_hooks_must_be_valid
      return if kamal_hooks.blank?

      parsed = JSON.parse(kamal_hooks)
      return errors.add(:kamal_hooks, :not_a_json_object) unless parsed.is_a?(Hash)

      unknown = parsed.keys - KAMAL_HOOK_NAMES
      if unknown.any?
        errors.add(:kamal_hooks, :unknown_hooks,
                   names: unknown.join(I18n.t("common.list_separator")))
      end
      errors.add(:kamal_hooks, :hook_not_a_string) unless parsed.values.all? { |v| v.is_a?(String) }
    rescue JSON::ParserError
      errors.add(:kamal_hooks, :not_a_json_object)
    end

    def registry_secret_must_not_collide
      return if registry_credential.nil? || kamal_secrets.blank?
      return if errors[:config_yaml].any? || errors[:destination].any?

      env = parsed_config.registry_password_env
      return if env.blank?

      return unless kamal_secrets.match?(/^\s*#{Regexp.escape(env)}\s*=/)

      errors.add(:kamal_secrets, :registry_secret_collision, env: env)
    end

    def kamal_secret_edits_must_be_valid
      Array(@kamal_secret_edit_errors).each do |kind, name|
        errors.add(:kamal_secrets, :"secret_#{kind}", name: name)
      end
    end

    def app_hosts_cache_key
      # Separate with NUL rather than a space: the three segments may themselves be arbitrarily long
      # and contain arbitrary whitespace, so use a separator almost impossible to appear in
      # YAML/identifiers, to avoid cache-key collisions where "a field boundary shifts but the
      # concatenated result happens to be identical".
      digest = Digest::SHA256.hexdigest(
        [ config_yaml, destination, destination_config_yaml ].join("\u0000")
      )

      "managed_app/#{id}/app_hosts/#{digest}"
    end
end

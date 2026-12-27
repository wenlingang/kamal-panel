# One saved state of an app's panel-side config (spec: config history). ManagedApp writes a row
# whenever deploy.yml, the destination, its file, the hooks or .kamal/secrets change, and an admin
# can put deploy.yml, the destination file and the hooks back from any row. Secret values are never
# kept: only each name and a keyed digest of its value, enough to say which secret changed.
class ConfigVersion < ApplicationRecord
  belongs_to :managed_app
  belongs_to :user, optional: true

  # How many rows an app keeps; older ones are dropped as new ones arrive.
  KEEP = 100
  SOURCES = %w[initial edit restore git].freeze
  FIELDS = %w[config_yaml destination destination_config_yaml kamal_hooks kamal_secrets].freeze
  # What a restore puts back. Secrets are not among them: their values were never stored.
  RESTORABLE = %w[config_yaml destination destination_config_yaml kamal_hooks].freeze

  encrypts :kamal_hooks
  serialize :secret_digests, coder: JSON, type: Hash
  serialize :changed_fields, coder: JSON, type: Array

  validates :source, inclusion: { in: SOURCES }

  scope :recent_first, -> { order(number: :desc) }

  # Records the app's current config. `baseline` is the state before the change when the app has
  # no history yet (it was created before history existed), so the first change still has a diff.
  def self.record!(managed_app, user:, source:, changed:, baseline: nil, restored_from: nil)
    transaction do
      last = managed_app.config_versions.maximum(:number) || 0
      if last.zero? && baseline
        create!(baseline.merge(managed_app:, number: 1, source: "initial", changed_fields: []))
        last = 1
      end
      version = create!(snapshot(managed_app).merge(managed_app:, user:, number: last + 1, source:,
                                                     restored_from_number: restored_from, changed_fields: changed))
      stale = managed_app.config_versions.where(number: ..(version.number - KEEP))
      stale.delete_all
      version
    end
  end

  def self.snapshot(managed_app)
    attributes_for(config_yaml: managed_app.config_yaml, destination: managed_app.destination,
                   destination_config_yaml: managed_app.destination_config_yaml,
                   kamal_hooks: managed_app.kamal_hooks, kamal_secrets: managed_app.kamal_secrets)
  end

  def self.attributes_for(config_yaml:, destination:, destination_config_yaml:, kamal_hooks:, kamal_secrets:)
    { config_yaml: config_yaml.to_s, destination: destination.presence,
      destination_config_yaml: destination_config_yaml.presence, kamal_hooks: kamal_hooks.presence,
      secret_digests: secret_digests_for(kamal_secrets) }
  end

  # NAME=value lines of a dotenv file, the last assignment of a name winning (as dotenv does). The
  # value is digested with a panel-held key so a database reader cannot guess it offline.
  def self.secret_digests_for(text)
    key = Rails.application.key_generator.generate_key("kamal-panel/config-version-secret", 32)
    text.to_s.each_line.with_object({}) do |line, digests|
      match = line.match(/\A\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)\z/m)
      next unless match

      digests[match[1]] = OpenSSL::HMAC.hexdigest("SHA256", key, match[2].strip)
    end
  end

  def previous = managed_app.config_versions.where(number: ...number).order(number: :desc).first

  def hook_names
    parsed = JSON.parse(kamal_hooks.to_s)
    parsed.is_a?(Hash) ? parsed.keys.sort : []
  rescue JSON::ParserError
    []
  end

  # What changed against `other` (the previous version; nil for the first one), for the diff page.
  def comparison(other)
    Comparison.new(self, other)
  end

  # Whether restoring this version would change anything right now.
  def matches_current?(managed_app)
    RESTORABLE.all? { |field| managed_app.public_send(field).presence == public_send(field).presence }
  end

  class Comparison
    def initialize(version, previous)
      @version = version
      @previous = previous
    end

    attr_reader :version, :previous

    def config_yaml_lines = GitConfigDiff.unified(previous&.config_yaml, version.config_yaml)

    def destination_changed? = previous&.destination != version.destination

    def destination_config_lines = GitConfigDiff.unified(previous&.destination_config_yaml, version.destination_config_yaml)

    # Hook bodies are write-only in the panel (they can hold credentials), so only names are shown.
    def hooks
      before = hook_bodies(previous)
      after = hook_bodies(version)
      { added: (after.keys - before.keys).sort, removed: (before.keys - after.keys).sort,
        changed: (after.keys & before.keys).reject { |name| after[name] == before[name] }.sort }
    end

    def secrets
      before = previous&.secret_digests || {}
      after = version.secret_digests || {}
      { added: (after.keys - before.keys).sort, removed: (before.keys - after.keys).sort,
        changed: (after.keys & before.keys).reject { |name| after[name] == before[name] }.sort }
    end

    private
      def hook_bodies(record)
        parsed = JSON.parse(record&.kamal_hooks.to_s)
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError
        {}
      end
  end
end

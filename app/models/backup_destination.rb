# Where backups go. The provider decides which fields matter:
#   local      a directory on the panel host (the container's volume, or a disk / NAS mounted into it)
#   aliyun_oss Aliyun OSS through its S3-compatible API: pick the region, the endpoint follows
#   s3         any other S3-compatible service (AWS S3, Tencent COS, Huawei OBS, Cloudflare R2...)
#   private    self-hosted S3-compatible storage (MinIO, Ceph RGW, SeaweedFS...), path-style by default
class BackupDestination < ApplicationRecord
  PROVIDERS = %w[local aliyun_oss s3 private].freeze
  OBJECT_PROVIDERS = PROVIDERS - %w[local]

  # Aliyun OSS regions (mainland China, Hong Kong and overseas) whose S3-compatible endpoint is
  # https://s3.oss-<region>.aliyuncs.com; the bare region ID is also what SigV4 signs with.
  OSS_REGIONS = %w[
    cn-hangzhou cn-shanghai cn-nanjing cn-fuzhou cn-wuhan-lr cn-qingdao cn-beijing cn-zhangjiakou cn-huhehaote
    cn-wulanchabu cn-shenzhen cn-heyuan cn-guangzhou cn-chengdu cn-hongkong
    ap-southeast-1 ap-southeast-3 ap-southeast-5 ap-southeast-6 ap-southeast-7 ap-northeast-1 ap-northeast-2
    us-west-1 us-east-1 eu-central-1 eu-west-1 me-east-1
  ].freeze

  encrypts :secret_access_key

  attribute :oss_internal, :boolean, default: false

  has_many :backup_plans, dependent: :restrict_with_error
  has_many :panel_backup_settings, class_name: "InstanceSetting", foreign_key: :panel_backup_destination_id,
                                   inverse_of: :panel_backup_destination, dependent: :restrict_with_error
  has_many :panel_backups, dependent: :delete_all

  after_find :read_oss_internal
  before_validation :normalize

  validates :name, presence: true, uniqueness: true
  validates :provider, inclusion: { in: PROVIDERS }
  validates :endpoint, :bucket, :access_key_id, :secret_access_key, presence: true, if: :object_storage?
  validates :bucket, format: { with: /\A[a-z0-9][a-z0-9.\-]{1,61}[a-z0-9]\z/ }, allow_blank: true, if: :object_storage?
  validates :region, inclusion: { in: OSS_REGIONS }, if: :aliyun_oss?
  validates :directory, presence: true, if: :local?
  validate :endpoint_must_be_http, if: :object_storage?
  validate :directory_must_be_absolute, if: :local?
  validate :provider_fixed_once_used, on: :update

  def self.default_directory = Rails.root.join("storage", "backups").to_s

  def local? = provider == "local"
  def aliyun_oss? = provider == "aliyun_oss"
  def object_storage? = OBJECT_PROVIDERS.include?(provider)

  def key_for(rest) = [ prefix.presence, rest ].compact.join("/")

  def storage = local? ? LocalStorage.new(self) : ObjectStorage.new(self)

  def location
    return [ directory, prefix.presence ].compact.join("/") if local?

    "#{endpoint.to_s.sub(%r{\Ahttps?://}, '')} · #{[ bucket, prefix.presence ].compact.join('/')}"
  end

  def check!
    storage.check!
    update_columns(last_checked_at: Time.current, last_check_error: nil)
    nil
  rescue ObjectStorage::Error => e
    update_columns(last_checked_at: Time.current, last_check_error: e.message.truncate(1000))
    e.message
  end

  def serializable_hash(options = nil)
    super(options).except("secret_access_key")
  end

  private
    def read_oss_internal
      self.oss_internal = endpoint.to_s.include?("-internal.") if has_attribute?(:provider) && has_attribute?(:endpoint) && aliyun_oss?
    end

    def normalize
      self.provider = provider.to_s.strip.presence || "s3"
      self.prefix = prefix.to_s.strip.delete_prefix("/").delete_suffix("/").presence

      if local?
        self.directory = directory.to_s.strip.presence&.then { |path| path == "/" ? path : path.chomp("/") } || self.class.default_directory
        self.endpoint = self.bucket = self.access_key_id = self.secret_access_key = nil
        self.region = "us-east-1"
        return
      end

      self.directory = nil
      self.bucket = bucket.to_s.strip
      self.access_key_id = access_key_id.to_s.strip
      if aliyun_oss?
        self.region = region.to_s.strip.delete_prefix("oss-")
        self.endpoint = "https://s3.oss-#{region}#{'-internal' if oss_internal}.aliyuncs.com"
        self.path_style = false
      else
        self.path_style = true if provider == "private" && provider_changed? && provider_was == "aliyun_oss"
        self.region = region.to_s.strip.presence || "us-east-1"
        self.endpoint = endpoint.to_s.strip.chomp("/")
      end
    end

    def endpoint_must_be_http
      uri = URI.parse(endpoint.to_s)
      errors.add(:endpoint, :invalid) unless uri.is_a?(URI::HTTP) && uri.host.present?
    rescue URI::InvalidURIError
      errors.add(:endpoint, :invalid)
    end

    # Earlier backups are recorded against this destination; under another provider they could
    # neither be downloaded nor pruned (removing a file that isn't there would count as done).
    def provider_fixed_once_used
      return unless provider_changed?
      return unless backup_plans.joins(:backup_runs).merge(BackupRun.where.not(object_key: nil)).exists? || panel_backups.where.not(object_key: nil).exists?

      errors.add(:provider, :in_use)
    end

    def directory_must_be_absolute
      path = directory.to_s
      errors.add(:directory, :invalid) unless path.start_with?("/") && path.split("/").none? { |part| part == ".." }
    end
end

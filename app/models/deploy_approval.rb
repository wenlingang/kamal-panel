# A panel deploy of a protected app (ManagedApp#require_deploy_approval), waiting for a second
# person. Approving runs it through the usual path (AuditLog.start!, RunActionJob); the requester
# can't approve their own request but may withdraw it by rejecting.
class DeployApproval < ApplicationRecord
  STATUSES = %w[pending approved rejected].freeze

  belongs_to :managed_app
  # The requester.
  belongs_to :user
  belongs_to :decided_by, class_name: "User", optional: true
  belongs_to :audit_log, optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :target_version, presence: true

  scope :pending, -> { where(status: "pending") }

  def pending? = status == "pending"
  def approvable_by?(user) = pending? && user.id != user_id
end

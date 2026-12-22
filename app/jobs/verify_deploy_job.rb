# Judges a succeeded deploy once its watch window is over (DeployVerification.watch! schedules it).
class VerifyDeployJob < ApplicationJob
  queue_as :alerts

  discard_on ActiveJob::DeserializationError
  retry_on StandardError, wait: :polynomially_longer, attempts: 5

  def perform(deploy_event)
    DeployVerification.call(deploy_event)
  end
end

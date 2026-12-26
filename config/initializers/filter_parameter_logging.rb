# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :config_yaml, :destination_config_yaml, :value, :kamal_hooks,
  # A notification channel's target is a webhook URL that carries its token (or mail addresses).
  :target,
  # The two-step verification field also takes recovery codes, which work until used.
  /\Acode\z/
]

# Backup downloads redirect to a signed object-storage link: whoever reads the log could fetch the
# whole dump while it is valid. "Redirected to [FILTERED]" instead.
Rails.application.config.filter_redirect << /X-Amz-Signature=/

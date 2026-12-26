class ApplicationJob < ActiveJob::Base
  # Active Job restores the locale of whoever enqueued the job. Everything a job stores (poll errors,
  # blocked reasons, backup failures) is read later by everyone, so it is written in the panel's
  # default language, like notifications; code that renders for one person switches explicitly
  # (RunActionJob#result_html).
  around_perform { |_job, block| I18n.with_locale(I18n.default_locale, &block) }
end

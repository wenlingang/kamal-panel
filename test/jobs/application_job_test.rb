require "test_helper"

class ApplicationJobTest < ActiveJob::TestCase
  class LocaleProbeJob < ApplicationJob
    cattr_accessor :seen

    def perform = self.class.seen = I18n.locale
  end

  test "runs in the default locale even when enqueued from an English page" do
    I18n.with_locale(:en) { LocaleProbeJob.perform_later }
    perform_enqueued_jobs

    assert_equal I18n.default_locale, LocaleProbeJob.seen
  end
end

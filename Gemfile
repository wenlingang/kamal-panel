source "https://rubygems.org"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.3", ">= 8.1.3.1"
# The modern asset pipeline for Rails [https://github.com/rails/propshaft]
gem "propshaft"
# Use sqlite3 as the database for Active Record
gem "sqlite3", ">= 2.1"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"
# Use JavaScript with ESM import maps [https://github.com/rails/importmap-rails]
gem "importmap-rails"
# Hotwire's SPA-like page accelerator [https://turbo.hotwired.dev]
gem "turbo-rails"
# Hotwire's modest JavaScript framework [https://stimulus.hotwired.dev]
gem "stimulus-rails"

# Use Active Model has_secure_password
# [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
gem "bcrypt", "~> 3.1.7"

# QR code for setting up two-step verification (account → two-step verification). Pure Ruby, MIT.
gem "rqrcode", "~> 3.1"

# Rails' built-in locale is English only. The panel UI is in Chinese, and strings like
# time_ago_in_words and validation error messages come from Rails rather than this repo's templates;
# without this gem they would show up in English mixed into Chinese pages ("less than a minute前").
gem "rails-i18n"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Use the database-backed adapters for Rails.cache, Active Job, and Action Cable
gem "solid_cache"
gem "solid_queue"
gem "solid_cable"

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

# Deploy this application anywhere as a Docker container [https://kamal-deploy.org] Kamal is this
# project's core dependency: we directly reuse its config parsing and command generation. require:
# false is deliberate: kamal loads the Thor CLI, so we only require it locally where needed.
#
# The version can be overridden by KAMAL_GEM_VERSION, solely for CI's compatibility matrix (see
# .github/workflows/ci.yml). Not KAMAL_VERSION: Kamal injects that into every app container as the
# image version (a git sha), so the panel deployed with Kamal would fail to boot in bundler.
# The panel relies on Kamal's internal behavior in four places, from config parsing, container
# labels, and lock directory format to CLI arguments; this is the
# unavoidable cost of the "require the gem directly" approach and must surface automatically in CI,
# rather than waiting for users to report "the panel is totally broken after upgrading Kamal" (main
# design §9.4). Day-to-day development and the main test job never set this variable, and use the
# default constraint below and the version pinned in Gemfile.lock.
gem "kamal", ENV.fetch("KAMAL_GEM_VERSION", "~> 2.12"), require: false

# Add HTTP asset caching/compression and X-Sendfile acceleration to Puma
# [https://github.com/basecamp/thruster/]
gem "thruster", require: false

group :development, :test do
  # See
  # https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Audits gems for known security defects (use config/bundler-audit.yml to ignore issues)
  gem "bundler-audit", require: false

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false
end

group :development do
  # Use console on exceptions pages [https://github.com/rails/web-console]
  gem "web-console"
end

group :test do
  # Use system testing [https://guides.rubyonrails.org/testing.html#system-testing]
  gem "capybara"
  gem "selenium-webdriver"

  # SSH client used by the fake host test fixture (test/support/fake_host_helper.rb)
  gem "net-ssh"
end

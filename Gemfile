# frozen_string_literal: true

source "https://rubygems.org"
git_source(:github) { |repo| "https://github.com/#{repo}.git" }

ruby "4.0.10"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.4.1"

# Use postgresql as the database for Active Record
gem "pg"

# Use Puma as rollback ballast while Falcon is rolled out.
gem "puma", "~> 7.2"
gem "falcon", require: false
gem "falcon-rails"

# Reduces boot times through caching
gem "bootsnap", ">= 1.18.0", require: false
gem "benchmark"
gem "json", ">= 2.19.2"


# Build JSON APIs with ease [https://github.com/rails/jbuilder]
gem "jbuilder", "~> 2.11"

# Use devise for authentication
gem "devise"
gem "devise-security"
gem "devise-pwned_password"
gem "devise-jwt"
gem "devise_invitable", ">= 2.0.12"
gem "webauthn", "~> 3.4.5"
gem "rotp"


# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[windows jruby]

# Add ostruct for Ruby 3.5 compatibility with shoulda-callback-matchers
gem "ostruct"
gem "tsort"

# Rails 8 solid adapters for improved performance
gem "solid_cache"
gem "solid_cable"


# Use Active Storage variants [https://guides.rubyonrails.org/active_storage_overview.html#transforming-images]
gem "image_processing", "~> 2.0.3"
gem "ruby-vips", "~> 2.3", require: false

# Modern frontend bundling with Vite
gem "vite_rails", "~> 3.0"

# Propshaft for asset pipeline (lighter than Sprockets)
gem "propshaft"

# Deployment with Kamal
gem "kamal", require: false

# Lightweight alternative to countries gem
gem "iso_country_codes"

# #--- gems for server & infra configuration ---##
gem "dotenv-rails"
gem "foreman"

# Memory allocator is handled by Docker/system level

# Add Ahoy for event tracking
gem "ahoy_matey"


# Security scanning
gem "brakeman", require: false

# currency list and conversion
gem "money"

# Phone number validation using Google's libphonenumber
gem "phonelib"

# aws storage account
gem "aws-sdk-s3", require: false

# Search gems
gem "pg_search", "~> 2.3"

# For Soft deletion
gem "discard", "~> 1.2"


# Role management library with resource scoping
gem "rolify", "~> 6.0"

# OAuth Gems
gem "omniauth-google-oauth2", "~> 1.1", ">= 1.1.2"
gem "omniauth-github", "~> 2.0"
gem "omniauth-rails_csrf_protection", "~> 1.0", require: false

# Pundit gem for user authorization
gem "pundit", "~> 2.2"

# Auditing for tracking changes
gem "audited", "~> 5.0"

# Data migration gem to migrate data alongside schema changes
gem "data_migrate"

# pagy for Pagination
gem "pagy", "~> 8.0"

gem "nokogiri", ">= 1.19.1", force_ruby_platform: RUBY_PLATFORM.include?("musl")

# Manage application specific business logic. https://github.com/AaronLasseigne/active_interaction
gem "active_interaction"

# For stripe payments
gem "stripe"

# Official SDK for Razorpay Payment Links, webhook/payment-link signature
# verification and RazorpayX payout requests. Keep the range on the audited
# 3.2 patch line because this wraps money movement and secrets.
gem "razorpay", "~> 3.2.3"

# Background job processing adapter and dashboard
gem "mission_control-jobs"
gem "solid_queue", "~> 0.6"

# Database search and optimization (Ankane's gems)
gem "pghero"           # PostgreSQL performance dashboard
gem "dexter"           # Automatic index suggestions

# Dashboard for structured events emitted via Rails.event
gem "rails_event_viewer", "~> 0.4.1"

# PDF generator - using Ferrum PDF for modern Chrome-based PDF generation
gem "ferrum_pdf", ">= 3.0.0"

gem "activerecord-import"

# For finding the vulnerabilities in the gems
gem "bundler-audit", require: false
gem "ruby_audit", require: false

# For reporting messages, exceptions, and tracing events.
gem "sentry-rails"
gem "sentry-ruby", "~> 5.17"

gem "rubyzip", "~> 3.4"

gem "httparty"
gem "observer"

# Faraday HTTP client adapter for Faraday 2.0+
gem "faraday", ">= 2.14.1"
gem "faraday-net_http"
gem "mcp", "~> 1.12.0"

# Country information and timezones
gem "countries", "~> 6.0"

# Use google calendar for integration with Miru
gem "google-api-client", require: "google/apis/calendar_v3"

group :development, :test, :ci do
  # See https://edgeguides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", ">= 1.0.0", platforms: %i[mri windows]

  # Add Rubocop to lint and format Ruby code
  gem "rubocop", ">= 1.85.1", require: false
  gem "rubocop-performance", require: false
  gem "rubocop-rails", require: false
  gem "rubocop-rspec", require: false
  gem "rubocop-capybara", require: false
  gem "rubocop-factory_bot", require: false
  gem "rubocop-thread_safety", require: false
  gem "reek", require: false

  # Use RSpec as the testing framework
  gem "rspec-rails", "~> 8.0"

  # For JUnit test output for CI
  gem "rspec_junit_formatter"


  # Simple one-liner tests for common Rails functionality
  gem "shoulda-callback-matchers", "~> 1.1.1"
  gem "shoulda-matchers", "~> 5.1"

  # Use factory-bot to replace fixtures
  gem "factory_bot_rails"

  # Use Faker for fake data
  gem "faker"

  # Tapioca for Sorbet type checking [https://github.com/Shopify/tapioca]
  gem "tapioca", require: false
  gem "sorbet-runtime"
  gem "spoom", require: false

  # Added rails controller to use render_template
  gem "rails-controller-testing", "~> 1.0", ">= 1.0.5"

  # To record response of outgoing API calls
  gem "vcr", "~> 6.4.0"
  gem "webmock", "~> 3.26.2"
  gem "i18n-tasks", require: false
end

group :development do
  # Use console on exceptions pages [https://github.com/rails/web-console]
  gem "web-console", ">= 4.1.0"


  gem "letter_opener"
  gem "letter_opener_web"
  gem "nkf"
end

group :test, :ci do
  gem "capybara", ">= 3.26"
  gem "cuprite"
  gem "falcon-capybara"

  # Use Codecov for code coverage analysis
  gem "simplecov", require: false

  # Strategies for cleaning databases in Ruby.
  gem "database_cleaner", "~> 2.0"
  gem "hash_dot"

  gem "rspec-retry"

  # Enhanced RSpec reporting and formatting
  gem "rspec-instafail", "~> 1.0"  # Show failures immediately
  gem "super_diff", "~> 0.10"  # Better diff output
  gem "test-prof", "~> 1.3"  # Performance profiling for tests
end

# https://github.com/grosser/parallel_tests
gem "parallel_tests", group: [:development, :test]

# CORS: https://github.com/cyu/rack-cors
gem "rack-cors", "2.0.0"
gem "rack-attack"

# Administrate dashboard - removed
# gem "administrate"

# YAML parser - Ruby 4.0.1 includes Psych 5 by default
# Uncommenting would force a specific version if needed
# gem "psych", "~> 5"

# Email delivery service
gem "postmark-rails"

# https://github.com/ankane/strong_migrations
gem "strong_migrations"

gem "redis", "~> 5.4"
gem "dotenv", groups: [:development, :test]

gem "posthog-ruby", "~> 3.34.3", require: "posthog"
gem "posthog-rails", "~> 3.26.6"
gem "opentelemetry-sdk", "~> 1.13", require: false
gem "opentelemetry-logs-sdk", "~> 0.8", require: false
gem "opentelemetry-exporter-otlp-logs", "~> 0.7", require: false

gem "rqrcode", "~> 3.2"

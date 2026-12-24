# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# CI tests the oldest Solid Queue the gemspec allows as well as the latest.
gem "solid_queue", ENV["SOLID_QUEUE_VERSION"] unless ENV["SOLID_QUEUE_VERSION"].to_s.empty?

gem "minitest", ">= 5.20"
gem "rack-test", "~> 2.1"
gem "rake", "~> 13.0"
gem "rubocop-rails-omakase", require: false
gem "sqlite3", ">= 2.1"

# The database driver DATABASE_URL needs, when it isn't SQLite.
case ENV["DATABASE_URL"]
when /\Apostgres/ then gem "pg", ">= 1.5"
when /\Atrilogy/ then gem "trilogy", ">= 2.9"
end

# bin/demo and bin/screenshots
gem "puma", require: false
gem "rack-session", require: false

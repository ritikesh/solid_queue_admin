# frozen_string_literal: true

require_relative "lib/solid_queue_admin/version"

Gem::Specification.new do |spec|
  spec.name = "solid_queue_admin"
  spec.version = SolidQueueAdmin::VERSION
  spec.authors = [ "Ritikesh" ]
  spec.summary = "An admin for Solid Queue: a Ruby API, a JSON API and a built-in dashboard, mounted as a plain Rack app."
  spec.description = <<~DESC
    solid_queue_admin lets you inspect and operate Solid Queue: jobs by status, failed jobs grouped
    by error, retries and discards in bounded batches, queues, processes, recurring tasks and batches.
    It ships a Ruby API of plain value objects, JSON endpoints and an optional dependency-free HTML
    dashboard, all served by a mountable Rack app with authorization, audit and CSRF hooks.
  DESC
  spec.homepage = "https://github.com/ritikesh/solid_queue_admin"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*", "README.md", "CHANGELOG.md", "LICENSE.txt", "LICENSE-lucide.txt"]
  spec.require_paths = [ "lib" ]

  spec.add_dependency "rack", ">= 2.2.4"
  spec.add_dependency "solid_queue", ">= 1.1"
end

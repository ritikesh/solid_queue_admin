# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"
# An in-memory SQLite database, unless DATABASE_URL names another (CI runs PostgreSQL and MySQL too).
ENV["DATABASE_URL"] = "sqlite3::memory:" if ENV["DATABASE_URL"].to_s.empty?

require "logger"
require "rails"
require "active_record/railtie"
require "active_job/railtie"
require "action_controller/railtie"
require "solid_queue"
require "solid_queue_admin"
require "solid_queue_admin/app"

# A minimal Rails application so Solid Queue's engine loads its models, on a database given Solid
# Queue's own schema afresh.
class TestApp < Rails::Application
  config.root = File.expand_path("..", __dir__)
  config.eager_load = false
  config.logger = Logger.new(nil)
  config.active_support.deprecation = :silence
  config.active_job.queue_adapter = :solid_queue
  config.secret_key_base = "test" * 16
  config.active_record.maintain_test_schema = false
end

TestApp.initialize!
TestApp.routes.draw do
  mount SolidQueueAdmin::App, at: "/ops/jobs"
end
ActiveJob::Base.logger = Logger.new(nil)
SolidQueue.logger = Logger.new(nil)

ActiveRecord::Migration.verbose = false
# The schema drops and recreates each table; foreign keys aren't checked meanwhile, so a database
# that kept an earlier run's tables (PostgreSQL, MySQL) takes it in any order.
ActiveRecord::Base.connection.disable_referential_integrity do
  load File.join(Gem.loaded_specs.fetch("solid_queue").full_gem_path, "lib/generators/solid_queue/install/templates/db/queue_schema.rb")
end

require "minitest/autorun"
require "rack/test"

class ReportJob < ActiveJob::Base
  queue_as :default
  def perform(*); end
end

class MailerJob < ActiveJob::Base
  queue_as :mailers
  def perform(*); end
end

class LimitedJob < ActiveJob::Base
  queue_as :default
  limits_concurrency to: 1, key: ->(*) { "limited" }
  def perform(*); end
end

class SolidQueueAdminTest < Minitest::Test
  MODELS = %w[
    BatchExecution BlockedExecution ClaimedExecution FailedExecution ReadyExecution ScheduledExecution
    RecurringExecution RecurringTask Semaphore Pause Process Job Batch
  ].freeze

  def setup
    SolidQueueAdmin.reset_config!
  end

  def teardown
    # Older Solid Queue versions have no batches.
    MODELS.each { |name| SolidQueue.const_get(name).delete_all if SolidQueue.const_defined?(name) }
    SolidQueueAdmin.reset_config!
  end

  # Older Solid Queue versions have no batches; tests that make them skip there.
  def needs_batches!
    skip "Solid Queue #{SolidQueue::VERSION} has no batches" unless SolidQueueAdmin.batches_supported?
  end

  # Replaces a method of an object for the block.
  def override(object, name, value)
    original = object.method(name)
    object.define_singleton_method(name) { |*, **| value }
    yield
  ensure
    object.singleton_class.send(:remove_method, name)
    object.define_singleton_method(name, original) unless object.respond_to?(name)
  end

  # --- building jobs in each status ---

  def enqueue(job_class = ReportJob, *args, queue: nil, wait: nil)
    job = job_class.new(*args)
    job = job.set(queue: queue) if queue
    job = job.set(wait: wait) if wait
    job.enqueue
    SolidQueue::Job.find(job.provider_job_id)
  end

  def ready_job(...) = enqueue(...)

  def scheduled_job(job_class = ReportJob, *args, **options)
    enqueue(job_class, *args, wait: 1.hour, **options)
  end

  def failed_job(job_class = ReportJob, *args, error: RuntimeError.new("boom"), queue: nil)
    job = enqueue(job_class, *args, queue: queue)
    claim(job)
    error.set_backtrace([ "app/jobs/report_job.rb:3:in `perform'", "/gems/activejob/lib/active_job/execution.rb:1" ])
    job.claimed_execution.failed_with(error)
    job.reload
  end

  def in_progress_job(job_class = ReportJob, *args, process: nil)
    job = enqueue(job_class, *args)
    claim(job, process)
    job.reload
  end

  def finished_job(job_class = ReportJob, *args, finished_at: Time.current)
    job = enqueue(job_class, *args)
    job.ready_execution.destroy!
    job.update!(finished_at: finished_at)
    job
  end

  def blocked_job
    enqueue(LimitedJob)
    enqueue(LimitedJob).tap { |job| assert job.blocked? }
  end

  def worker(name: "worker-1", heartbeat: Time.current, supervisor: nil)
    SolidQueue::Process.create!(kind: "Worker", name: name, pid: 123, hostname: "host-1", last_heartbeat_at: heartbeat,
                                supervisor_id: supervisor&.id, metadata: { queues: "*", thread_pool_size: 3 })
  end

  def claim(job, process = nil)
    process ||= SolidQueue::Process.first || worker
    job.ready_execution&.destroy!
    SolidQueue::ClaimedExecution.create!(job_id: job.id, process_id: process.id)
  end

  def recurring_task(key = "nightly_report", schedule: "every day at 3am", class_name: "ReportJob")
    SolidQueue::RecurringTask.create!(key: key, schedule: schedule, class_name: class_name, arguments: [ 1 ], queue_name: "default", static: true)
  end
end

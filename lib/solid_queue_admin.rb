# frozen_string_literal: true

require "solid_queue"
require "solid_queue_admin/version"
require "solid_queue_admin/configuration"
require "solid_queue_admin/values"
require "solid_queue_admin/filter"
require "solid_queue_admin/keyset"
require "solid_queue_admin/error_sql"
require "solid_queue_admin/statuses"
require "solid_queue_admin/queries/jobs"
require "solid_queue_admin/queries/job_detail"
require "solid_queue_admin/queries/summaries"
require "solid_queue_admin/queries/batches"
require "solid_queue_admin/actions"
require "solid_queue_admin/basic_auth"

# An admin for Solid Queue. Everything below is the Ruby API: reads return the Data values defined in
# solid_queue_admin/values.rb and actions return an ActionResult. SolidQueueAdmin::App (required
# separately, or loaded on first reference) serves the same API as JSON and an optional dashboard.
module SolidQueueAdmin
  autoload :App, "solid_queue_admin/app"

  class << self
    # An `authorize` asking for one username and password (HTTP Basic), for apps with no sign-in of
    # their own: `config.authorize = SolidQueueAdmin.basic_auth("admin", ENV.fetch("JOBS_PASSWORD"))`.
    def basic_auth(username, password, realm: "Solid Queue") = BasicAuth.new(username, password, realm: realm)

    # --- reads ---------------------------------------------------------------------------------------

    # A Page of Job values in one status (:failed, :in_progress, :blocked, :scheduled, :ready, :finished).
    def jobs(status, filter: nil, before: nil, after: nil, per_page: nil)
      Queries::Jobs.new(status: status, filter: filter, before: before, after: after, per_page: per_page).call
    end

    # A JobDetail. Raises NotFound.
    def job(id) = Queries::JobDetail.new(id).call

    # Counts of jobs per status.
    def counts = Queries::Counts.new.call

    # ErrorGroup values for failed jobs, largest first.
    def error_groups(filter: nil) = Queries::ErrorGroups.new(filter: filter).call

    # QueueInfo values, by name.
    def queues = Queries::Queues.new.call

    # ProcessInfo values.
    def processes = Queries::Processes.new.call

    # RecurringTaskInfo values, by key.
    def recurring_tasks = Queries::RecurringTasks.new.call

    # Whether the installed Solid Queue has batches and their migration has run.
    def batches_supported? = Queries::Batches.supported?

    # A Page of BatchInfo values. status: nil, :pending, :enqueued, :completed or :failed. Raises
    # Unsupported when batches aren't available.
    def batches(status: nil, before: nil, after: nil, per_page: nil)
      Queries::Batches.new(status: status, before: before, after: after, per_page: per_page).call
    end

    # A BatchDetail with a Page of its jobs. Raises NotFound or Unsupported.
    def batch(id, before: nil, after: nil, per_page: nil)
      Queries::BatchDetail.new(id, before: before, after: after, per_page: per_page).call
    end

    # --- actions (each calls config.on_action with the actor) ----------------------------------------

    def retry_job(id, actor: nil) = Actions.retry_job(id, actor: actor)
    def retry_jobs(ids: nil, filter: nil, actor: nil) = Actions.retry_jobs(ids: ids, filter: filter, actor: actor)
    def discard_job(id, actor: nil) = Actions.discard_job(id, actor: actor)

    def discard_jobs(status:, ids: nil, filter: nil, actor: nil)
      Actions.discard_jobs(status: status, ids: ids, filter: filter, actor: actor)
    end

    def pause_queue(name, actor: nil) = Actions.pause_queue(name, actor: actor)
    def resume_queue(name, actor: nil) = Actions.resume_queue(name, actor: actor)
    def run_recurring_task(key, actor: nil) = Actions.run_recurring_task(key, actor: actor)

    def clear_finished(finished_before: nil, older_than: nil, class_name: nil, actor: nil)
      Actions.clear_finished(finished_before: finished_before, older_than: older_than, class_name: class_name, actor: actor)
    end

    def clear_finished_supported? = Actions.clear_supported?
  end
end

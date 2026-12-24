# frozen_string_literal: true

require "json"
require "time"

module SolidQueueAdmin
  # Every value the Ruby API returns is an immutable Data object that serializes to plain JSON types.
  # Times become ISO 8601 strings in UTC with milliseconds, symbols become strings, and nested values
  # serialize themselves. The attribute names are the JSON keys, documented in the README.
  module Serializable
    def as_json(*)
      to_h.transform_keys(&:to_s).transform_values { |value| Serializable.dump(value) }
    end

    def to_json(*args)
      as_json.to_json(*args)
    end

    def self.dump(value)
      case value
      when Serializable then value.as_json
      when Time, DateTime then value.to_time.utc.iso8601(3)
      when Date then value.iso8601
      when Symbol then value.to_s
      when Hash then value.to_h { |key, item| [ key.to_s, dump(item) ] }
      when Array then value.map { |item| dump(item) }
      else value
      end
    end
  end

  # One Solid Queue job in one status.
  Job = Data.define(
    :id, :active_job_id, :class_name, :queue_name, :priority, :status, :arguments, :concurrency_key,
    :batch_id, :enqueued_at, :scheduled_at, :finished_at, :status_since, :error_class, :error_message,
    :process_id, :blocked_until
  ) do
    include Serializable

    def failed? = status == :failed
    def finished? = status == :finished
  end

  # A failed job's error, as Solid Queue stored it.
  ErrorInfo = Data.define(:exception_class, :message, :backtrace) do
    include Serializable
  end

  # A job with everything known about it.
  JobDetail = Data.define(:job, :serialized, :executions, :exception_executions, :error, :process, :recurring_task_key, :attempts) do
    include Serializable
  end

  # A page of a keyset-paginated list, newest first. Pass next_cursor as `before:` for older items and
  # prev_cursor as `after:` for newer ones; each is nil when there is nothing more that way.
  Page = Data.define(:items, :next_cursor, :prev_cursor, :per_page) do
    include Serializable

    def each(&) = items.each(&)
    def empty? = items.empty?
    def size = items.size
  end

  Counts = Data.define(:failed, :in_progress, :blocked, :scheduled, :ready, :finished) do
    include Serializable

    def [](status) = public_send(status)
  end

  ErrorGroup = Data.define(:error_class, :count, :latest_at, :latest_job_id, :latest_message) do
    include Serializable
  end

  QueueInfo = Data.define(:name, :size, :paused, :latency, :oldest_enqueued_at) do
    include Serializable

    def paused? = paused
  end

  ProcessInfo = Data.define(
    :id, :kind, :name, :hostname, :pid, :supervisor_id, :metadata, :last_heartbeat_at, :created_at, :alive, :claimed_count
  ) do
    include Serializable

    def alive? = alive
  end

  RecurringTaskInfo = Data.define(
    :key, :class_name, :command, :schedule, :queue_name, :priority, :arguments, :description, :static,
    :last_enqueued_at, :next_time
  ) do
    include Serializable
  end

  BatchInfo = Data.define(
    :id, :active_job_batch_id, :description, :status, :total_jobs, :pending_jobs, :completed_jobs, :failed_jobs,
    :progress, :metadata, :enqueued_at, :finished_at, :failed_at, :created_at
  ) do
    include Serializable
  end

  BatchDetail = Data.define(:batch, :jobs) do
    include Serializable
  end

  # What an action did. `job_ids` lists the jobs acted on; `remaining` is true when a bulk action stopped at
  # the max_bulk limit with more jobs still matching.
  ActionResult = Data.define(:action, :count, :job_ids, :remaining, :details) do
    include Serializable

    def remaining? = remaining
  end
end

# frozen_string_literal: true

module SolidQueueAdmin
  # The statuses a job can be in, and where Solid Queue keeps each one. A job's status is found from the
  # execution table that holds it; finished jobs are those with finished_at set.
  module Statuses
    ALL = %i[ failed in_progress blocked scheduled ready finished ].freeze
    EXECUTIONS = {
      failed: "SolidQueue::FailedExecution",
      in_progress: "SolidQueue::ClaimedExecution",
      blocked: "SolidQueue::BlockedExecution",
      scheduled: "SolidQueue::ScheduledExecution",
      ready: "SolidQueue::ReadyExecution"
    }.freeze
    DISCARDABLE = %i[ failed blocked scheduled ready ].freeze

    module_function

    def fetch(status)
      status = status.to_s.to_sym
      ALL.include?(status) ? status : raise(InvalidRequest.new("unknown status #{status}", code: :invalid))
    end

    def execution_model(status)
      EXECUTIONS.fetch(status).constantize
    end

    # Which execution tables have their own queue_name column (the others need the jobs table for it).
    def queue_on_execution?(status) = %i[ blocked scheduled ready ].include?(status)

    # { job_id => [ status, execution or nil ] } for the given jobs, five indexed lookups at most.
    def resolve(jobs)
      ids = jobs.map(&:id)
      found = {}

      EXECUTIONS.each_key do |status|
        break if found.size == ids.size

        execution_model(status).where(job_id: ids - found.keys).each do |execution|
          found[execution.job_id] = [ status, execution ]
        end
      end

      jobs.each do |job|
        found[job.id] ||= [ job.finished_at ? :finished : nil, nil ]
      end
      found
    end

    # A failed execution's error as { exception_class:, message:, backtrace: }, tolerating odd rows.
    def error_of(execution)
      error = execution.error
      error = JSON.parse(error) rescue {} if error.is_a?(String)
      error = {} unless error.is_a?(Hash)

      {
        exception_class: error["exception_class"] || error[:exception_class],
        message: error["message"] || error[:message],
        backtrace: Array(error["backtrace"] || error[:backtrace])
      }
    end

    # A Job value from a SolidQueue::Job record and its execution in the given status.
    def job_value(record, status, execution = nil, error: nil)
      serialized = record.arguments.is_a?(Hash) ? record.arguments : {}
      error ||= error_of(execution).slice(:exception_class, :message) if execution.is_a?(SolidQueue::FailedExecution)

      Job.new(
        id: record.id,
        active_job_id: record.active_job_id,
        class_name: record.class_name,
        queue_name: record.queue_name,
        priority: record.priority,
        status: status,
        arguments: serialized.fetch("arguments", record.arguments.is_a?(Hash) ? [] : record.arguments),
        concurrency_key: record.concurrency_key,
        batch_id: record.has_attribute?(:batch_id) ? record.batch_id : nil,
        enqueued_at: record.created_at,
        scheduled_at: record.scheduled_at,
        finished_at: record.finished_at,
        status_since: status == :finished ? record.finished_at : execution&.created_at,
        error_class: error&.dig(:exception_class),
        error_message: error&.dig(:message),
        process_id: status == :in_progress ? execution&.process_id : nil,
        blocked_until: status == :blocked ? execution&.expires_at : nil
      )
    end
  end
end

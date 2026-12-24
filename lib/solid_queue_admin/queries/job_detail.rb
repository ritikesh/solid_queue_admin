# frozen_string_literal: true

module SolidQueueAdmin
  module Queries
    # One job with its error, process, recurring task and the other attempts of the same Active Job
    # (Active Job's retries enqueue a new Solid Queue job with the same active_job_id).
    class JobDetail
      ATTEMPTS_LIMIT = 50

      def initialize(id)
        @id = Integer(id.to_s, exception: false) || raise(NotFound.new("job #{id} not found"))
      end

      def call
        record = SolidQueue::Job.find_by(id: @id) || raise(NotFound.new("job #{@id} not found"))
        status, execution = Statuses.resolve([ record ]).fetch(record.id)
        serialized = record.arguments.is_a?(Hash) ? record.arguments : {}

        SolidQueueAdmin::JobDetail.new(
          job: Statuses.job_value(record, status, execution),
          serialized: serialized,
          executions: serialized["executions"],
          exception_executions: serialized["exception_executions"] || {},
          error: (ErrorInfo.new(**Statuses.error_of(execution)) if status == :failed),
          process: (process_of(execution) if status == :in_progress),
          recurring_task_key: recurring_task_key(record),
          attempts: attempts(record)
        )
      end

      private
        def process_of(execution)
          process = execution.process_id && SolidQueue::Process.find_by(id: execution.process_id)
          process && Processes.value(process, claimed_count: SolidQueue::ClaimedExecution.where(process_id: process.id).count)
        end

        def recurring_task_key(record)
          SolidQueue::RecurringExecution.where(job_id: record.id).pick(:task_key)
        end

        def attempts(record)
          return [] if record.active_job_id.blank?

          records = SolidQueue::Job.where(active_job_id: record.active_job_id).order(:id).limit(ATTEMPTS_LIMIT).to_a
          return [] if records.size < 2

          statuses = Statuses.resolve(records)
          records.map { |attempt| Statuses.job_value(attempt, *statuses.fetch(attempt.id)) }
        end
    end
  end
end

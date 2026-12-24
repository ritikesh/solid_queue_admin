# frozen_string_literal: true

module SolidQueueAdmin
  module Queries
    # How many jobs are in each status: one count per execution table, and finished jobs by finished_at.
    class Counts
      def call
        values = Statuses::EXECUTIONS.keys.to_h { |status| [ status, Statuses.execution_model(status).count ] }
        SolidQueueAdmin::Counts.new(**values, finished: SolidQueue::Job.where.not(finished_at: nil).count)
      end
    end

    # Failed jobs grouped by exception class, largest group first, with the latest failure of each.
    class ErrorGroups
      LIMIT = 200

      def initialize(filter: nil)
        @jobs = Jobs.new(status: :failed, filter: filter)
      end

      def call
        error_class = ErrorSql.extract(:exception_class)
        latest_id = Arel.sql("MAX(#{SolidQueue::FailedExecution.quoted_table_name}.#{SolidQueue::FailedExecution.quoted_primary_key})")

        rows = @jobs.scope.group(error_class)
          .order(Arel.sql("COUNT(*) DESC"), error_class)
          .limit(LIMIT)
          .pluck(error_class, Arel.sql("COUNT(*)"), latest_id)

        latest = SolidQueue::FailedExecution.where(id: rows.map(&:last))
          .pluck(:id, :job_id, :created_at, ErrorSql.extract(:message))
          .index_by(&:first)

        rows.map do |klass, count, latest_id|
          _, job_id, created_at, message = latest[latest_id]
          ErrorGroup.new(error_class: klass, count: count.to_i, latest_at: created_at, latest_job_id: job_id, latest_message: message)
        end
      end
    end

    # Every queue that has jobs, with how many are ready, whether it is paused, and its latency: the age
    # in seconds of its oldest ready job.
    class Queues
      def call
        now = Time.current
        paused = SolidQueue::Pause.pluck(:queue_name)
        names = (SolidQueue::Queue.all.map(&:name) | paused).sort
        sizes = SolidQueue::ReadyExecution.group(:queue_name).count
        oldest = SolidQueue::ReadyExecution.group(:queue_name).minimum(:created_at)

        names.map do |name|
          QueueInfo.new(
            name: name,
            size: sizes.fetch(name, 0),
            paused: paused.include?(name),
            latency: oldest[name] ? (now - oldest[name]).to_i.clamp(0, nil) : 0,
            oldest_enqueued_at: oldest[name]
          )
        end
      end
    end

    # Registered Solid Queue processes (supervisors, workers, dispatchers, schedulers).
    class Processes
      def self.value(process, claimed_count:)
        ProcessInfo.new(
          id: process.id,
          kind: process.kind,
          name: process.name,
          hostname: process.hostname,
          pid: process.pid,
          supervisor_id: process.supervisor_id,
          metadata: (process.metadata || {}).to_h,
          last_heartbeat_at: process.last_heartbeat_at,
          created_at: process.created_at,
          alive: process.last_heartbeat_at.present? && process.last_heartbeat_at > SolidQueue.process_alive_threshold.ago,
          claimed_count: claimed_count
        )
      end

      def call
        claimed = SolidQueue::ClaimedExecution.group(:process_id).count
        SolidQueue::Process.order(:id).map { |process| self.class.value(process, claimed_count: claimed.fetch(process.id, 0)) }
      end
    end

    # Recurring tasks with when each last enqueued a job and when it runs next.
    class RecurringTasks
      def call
        last = SolidQueue::RecurringExecution.group(:task_key).maximum(:run_at)
        SolidQueue::RecurringTask.order(:key).map { |task| self.class.value(task, last[task.key]) }
      end

      def self.value(task, last_enqueued_at)
        RecurringTaskInfo.new(
          key: task.key,
          class_name: task.class_name,
          command: task.command,
          schedule: task.schedule,
          queue_name: task.queue_name,
          priority: task.priority,
          arguments: task.arguments,
          description: task.description,
          static: task.static,
          last_enqueued_at: last_enqueued_at,
          next_time: (task.next_time rescue nil)
        )
      end
    end
  end
end

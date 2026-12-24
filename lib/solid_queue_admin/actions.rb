# frozen_string_literal: true

module SolidQueueAdmin
  # Every change goes through here, from the Ruby API and the Rack app alike: each action refuses in
  # read-only mode, does its work through Solid Queue's own models, and then calls the on_action hook
  # with the actor, the action's name and its details.
  #
  # Bulk actions take either `ids:` (job ids) or `filter:` (a Filter or Hash; an empty filter means every
  # job in the status) and act on at most config.max_bulk jobs, config.batch_size at a time. When more
  # jobs match than that, the result's `remaining` is true: run the action again to continue.
  module Actions
    module_function

    # Retries one failed job: its execution counters reset and it is dispatched again.
    def retry_job(id, actor: nil)
      perform(:retry, actor) do
        record = find_job(id)
        execution = record.failed_execution || raise(InvalidRequest.new("job #{record.id} has not failed", code: :not_failed))
        execution.retry
        result(:retry, [ record.id ], status: :failed)
      end
    end

    # Retries failed jobs by id, or all failed jobs matching a filter.
    def retry_jobs(ids: nil, filter: nil, actor: nil)
      perform(:retry, actor) do
        bulk(:retry, :failed, ids: ids, filter: filter) do |job_ids|
          SolidQueue::FailedExecution.retry_all(SolidQueue::Job.where(id: job_ids).to_a)
        end
      end
    end

    # Discards one job that is failed, blocked, scheduled or ready. In-progress jobs can't be discarded;
    # finished jobs are removed with clear_finished.
    def discard_job(id, actor: nil)
      perform(:discard, actor) do
        record = find_job(id)
        status, execution = Statuses.resolve([ record ]).fetch(record.id)
        ensure_discardable!(status)
        execution.discard
        result(:discard, [ record.id ], status: status)
      end
    end

    # Discards jobs in one status (failed, blocked, scheduled or ready) by id, or all matching a filter.
    def discard_jobs(status:, ids: nil, filter: nil, actor: nil)
      status = Statuses.fetch(status)
      perform(:discard, actor) do
        ensure_discardable!(status)
        model = Statuses.execution_model(status)
        bulk(:discard, status, ids: ids, filter: filter) do |job_ids|
          model.discard_all_from_jobs(SolidQueue::Job.where(id: job_ids).to_a)
        end
      end
    end

    def pause_queue(name, actor: nil)
      perform(:pause, actor) do
        queue = find_queue(name)
        queue.pause
        result(:pause, [], queue: queue.name)
      end
    end

    def resume_queue(name, actor: nil)
      perform(:resume, actor) do
        queue = find_queue(name)
        queue.resume
        result(:resume, [], queue: queue.name)
      end
    end

    # Enqueues a recurring task's job now, outside its schedule.
    def run_recurring_task(key, actor: nil)
      perform(:run_now, actor) do
        task = SolidQueue::RecurringTask.find_by(key: key.to_s) || raise(NotFound.new("recurring task #{key} not found"))
        active_job = task.enqueue(at: Time.current)
        raise Error.new("recurring task #{task.key} could not be enqueued", code: :not_enqueued) unless active_job

        job_id = active_job.respond_to?(:provider_job_id) ? active_job.provider_job_id : nil
        result(:run_now, [ job_id ].compact, task: task.key, active_job_id: active_job.job_id)
      end
    end

    # Deletes finished jobs that finished before a time (or `older_than` seconds ago; Solid Queue's
    # clear_finished_jobs_after by default), optionally only of one job class.
    def clear_finished(finished_before: nil, older_than: nil, class_name: nil, actor: nil)
      perform(:clear, actor) do
        unless clear_supported?
          raise Unsupported.new("this Solid Queue version can't clear finished jobs", code: :unsupported)
        end

        finished_before = clear_cutoff(finished_before, older_than)
        class_name = class_name.presence
        count = clearable(finished_before, class_name).count
        options = { finished_before: finished_before }
        options[:class_name] = class_name if class_name
        SolidQueue::Job.clear_finished_in_batches(**options)

        ActionResult.new(action: :clear, count: count, job_ids: [], remaining: false,
                         details: { finished_before: finished_before, class_name: class_name })
      end
    end

    def clear_supported? = SolidQueue::Job.respond_to?(:clear_finished_in_batches)

    # --- internals -----------------------------------------------------------------------------------

    def perform(action, actor)
      raise ReadOnlyError.new("solid_queue_admin is read-only", code: :read_only) if SolidQueueAdmin.config.read_only?

      yield.tap do |outcome|
        hook = SolidQueueAdmin.config.on_action
        hook&.call(actor, action, outcome.details.merge(count: outcome.count, job_ids: outcome.job_ids, remaining: outcome.remaining))
      end
    end
    private_class_method :perform

    def bulk(action, status, ids:, filter:)
      config = SolidQueueAdmin.config
      raise InvalidRequest.new("give ids or a filter, not both", code: :invalid) if ids && filter
      raise InvalidRequest.new("give ids or a filter", code: :invalid) if ids.nil? && filter.nil?

      query = Queries::Jobs.new(status: status, filter: filter)
      acted = []
      remaining = false

      if ids
        ids = Array(ids).map { |id| Integer(id.to_s, exception: false) || raise(InvalidRequest.new("#{id} is not a job id", code: :invalid)) }.uniq
        remaining = ids.size > config.max_bulk
        ids.first(config.max_bulk).each_slice(config.batch_size) do |slice|
          matching = query.scope.where(query.id_column.in(slice)).pluck(query.id_column)
          next if matching.empty?

          yield matching
          acted.concat(matching)
        end
      else
        last_id = 0
        loop do
          limit = [ config.batch_size, config.max_bulk - acted.size ].min
          break if limit <= 0

          matching = query.scope.where(query.id_column.gt(last_id)).reorder(query.id_column.asc).limit(limit).pluck(query.id_column)
          break if matching.empty?

          yield matching
          acted.concat(matching)
          last_id = matching.last
        end
        remaining = acted.size >= config.max_bulk && query.scope.where(query.id_column.gt(last_id)).exists?
      end

      details = { status: status }
      details[:filter] = query.filter.to_h.compact if filter
      result(action, acted, remaining: remaining, **details)
    end
    private_class_method :bulk

    def result(action, job_ids, remaining: false, **details)
      ActionResult.new(action: action, count: job_ids.size, job_ids: job_ids, remaining: remaining, details: details)
    end
    private_class_method :result

    def find_job(id)
      job_id = Integer(id.to_s, exception: false)
      (job_id && SolidQueue::Job.find_by(id: job_id)) || raise(NotFound.new("job #{id} not found"))
    end
    private_class_method :find_job

    def find_queue(name)
      name = name.to_s
      raise InvalidRequest.new("a queue name is required", code: :invalid) if name.empty?

      SolidQueue::Queue.find_by_name(name)
    end
    private_class_method :find_queue

    def ensure_discardable!(status)
      case status
      when :in_progress then raise InvalidRequest.new("jobs in progress can't be discarded", code: :in_progress)
      when :finished then raise InvalidRequest.new("finished jobs are cleared, not discarded", code: :finished)
      when nil then raise NotFound.new("job not found")
      end
    end
    private_class_method :ensure_discardable!

    def clear_cutoff(finished_before, older_than)
      if finished_before
        Filter.parse_time(finished_before, :finished_before)
      elsif older_than.present?
        seconds = Integer(older_than.to_s, exception: false)
        raise InvalidRequest.new("older_than must be a number of seconds", code: :invalid) unless seconds&.positive?

        Time.current - seconds
      else
        SolidQueue.clear_finished_jobs_after.ago
      end
    end
    private_class_method :clear_cutoff

    def clearable(finished_before, class_name)
      relation = SolidQueue::Job.where.not(finished_at: nil).where(SolidQueue::Job.arel_table[:finished_at].lt(finished_before))
      class_name ? relation.where(class_name: class_name) : relation
    end
    private_class_method :clearable
  end
end

# frozen_string_literal: true

module SolidQueueAdmin
  module Queries
    # Jobs in one status, newest first, keyset-paginated by job id.
    #
    # Lists read the execution table of the status (finished jobs: finished_at set) and join the jobs
    # table only when a filter needs one of its columns.
    class Jobs
      attr_reader :status, :filter, :per_page

      def initialize(status:, filter: nil, before: nil, after: nil, per_page: nil)
        @status = Statuses.fetch(status)
        @filter = Filter.build(filter)
        @before = Keyset.cursor(before, :before)
        @after = Keyset.cursor(after, :after)
        @per_page = SolidQueueAdmin.config.page_size(per_page)
        validate_filter!
      end

      def call
        Keyset.page(scope, id_column, before: @before, after: @after, per_page: per_page) { |ids| load(ids) }
      end

      # The relation of matching rows (execution rows, or jobs when finished), without order or limit.
      def scope
        relation = if status == :finished
          SolidQueue::Job.where.not(finished_at: nil)
        elsif joins_job?
          model.joins(:job)
        else
          model.all
        end
        apply(relation)
      end

      # The column holding the job id in #scope.
      def id_column
        status == :finished ? SolidQueue::Job.arel_table[:id] : model.arel_table[:job_id]
      end

      private
        def model = Statuses.execution_model(status)
        def jobs = SolidQueue::Job.arel_table

        def validate_filter!
          if (filter.error_class || filter.error_message) && status != :failed
            raise InvalidRequest.new("error filters apply to failed jobs only", code: :invalid)
          end
          if filter.process_id && status != :in_progress
            raise InvalidRequest.new("process_id applies to in-progress jobs only", code: :invalid)
          end
        end

        def joins_job?
          filter.class_name || filter.enqueued_from || filter.enqueued_to || filter.finished_from || filter.finished_to ||
            (filter.queue_name && !Statuses.queue_on_execution?(status)) ||
            ((filter.scheduled_from || filter.scheduled_to) && status != :scheduled)
        end

        def apply(relation)
          relation = relation.where(jobs[:class_name].eq(filter.class_name)) if filter.class_name
          relation = relation.where(queue_column.eq(filter.queue_name)) if filter.queue_name
          relation = relation.where(model.arel_table[:process_id].eq(filter.process_id)) if filter.process_id
          relation = range(relation, jobs[:created_at], filter.enqueued_from, filter.enqueued_to)
          relation = range(relation, scheduled_column, filter.scheduled_from, filter.scheduled_to)
          relation = range(relation, jobs[:finished_at], filter.finished_from, filter.finished_to)
          relation = relation.where(*ErrorSql.equals(:exception_class, filter.error_class)) if filter.error_class
          relation = relation.where(*ErrorSql.contains(:message, filter.error_message)) if filter.error_message
          relation
        end

        def range(relation, column, from, to)
          relation = relation.where(column.gteq(from)) if from
          relation = relation.where(column.lteq(to)) if to
          relation
        end

        def queue_column
          Statuses.queue_on_execution?(status) ? model.arel_table[:queue_name] : jobs[:queue_name]
        end

        def scheduled_column
          status == :scheduled ? model.arel_table[:scheduled_at] : jobs[:scheduled_at]
        end

        def load(ids)
          records = SolidQueue::Job.where(id: ids).index_by(&:id)
          executions = load_executions(ids)

          ids.filter_map do |id|
            next unless (record = records[id])

            execution = executions[id]
            error = execution && status == :failed ? { exception_class: execution[:error_class], message: execution[:error_message] } : nil
            Statuses.job_value(record, status, execution && execution[:record], error: error)
          end
        end

        # Execution rows for the page; for failed jobs only the error's class and message are read, not
        # the backtrace.
        def load_executions(ids)
          return {} if status == :finished

          if status == :failed
            model.where(job_id: ids)
              .pluck(:id, :job_id, :created_at, ErrorSql.extract(:exception_class), ErrorSql.extract(:message))
              .to_h do |id, job_id, created_at, error_class, error_message|
                record = model.instantiate("id" => id, "job_id" => job_id, "created_at" => created_at)
                [ job_id, { record: record, error_class: error_class, error_message: error_message } ]
              end
          else
            model.where(job_id: ids).to_h { |execution| [ execution.job_id, { record: execution } ] }
          end
        end
    end
  end
end

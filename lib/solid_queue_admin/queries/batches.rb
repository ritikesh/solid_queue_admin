# frozen_string_literal: true

module SolidQueueAdmin
  module Queries
    # Solid Queue batches, when the installed version has them and their migration has run.
    class Batches
      STATUSES = %i[ pending enqueued completed failed ].freeze

      def self.supported?
        return false unless SolidQueue.const_defined?(:Batch)

        batch = SolidQueue::Batch
        batch.respond_to?(:migrated?) ? batch.migrated? : batch.table_exists?
      rescue ActiveRecord::ActiveRecordError
        false
      end

      def self.require_support!
        raise Unsupported.new("batches need Solid Queue's batch support and its migration", code: :unsupported) unless supported?
      end

      def initialize(status: nil, before: nil, after: nil, per_page: nil)
        @status = status.presence&.to_sym
        raise InvalidRequest.new("unknown batch status #{status}", code: :invalid) if @status && !STATUSES.include?(@status)

        @before = before
        @after = after
        @per_page = SolidQueueAdmin.config.page_size(per_page)
      end

      def call
        self.class.require_support!

        Keyset.page(scope, SolidQueue::Batch.arel_table[:id], before: @before, after: @after, per_page: @per_page) do |ids|
          records = SolidQueue::Batch.where(id: ids).index_by(&:id)
          self.class.values(ids.filter_map { |id| records[id] })
        end
      end

      # BatchInfo values for batch records, counting the jobs of unfinished ones in two grouped queries.
      def self.values(records)
        unfinished = records.reject(&:finished_at).map(&:id)
        pending = unfinished.any? ? SolidQueue::BatchExecution.where(batch_id: unfinished).group(:batch_id).count : {}
        failed = unfinished.any? ? SolidQueue::FailedExecution.joins(:job).where(SolidQueue::Job.arel_table[:batch_id].in(unfinished)).group(SolidQueue::Job.arel_table[:batch_id]).count : {}

        records.map do |batch|
          total = batch.total_jobs.to_i
          if batch.finished_at
            pending_jobs, failed_jobs, completed_jobs = 0, batch[:failed_jobs].to_i, batch[:completed_jobs].to_i
          else
            pending_jobs = pending.fetch(batch.id, 0)
            failed_jobs = failed.fetch(batch.id, 0)
            completed_jobs = [ total - pending_jobs - failed_jobs, 0 ].max
          end

          BatchInfo.new(
            id: batch.id,
            active_job_batch_id: batch.active_job_batch_id,
            description: batch.description,
            status: status_of(batch),
            total_jobs: total,
            pending_jobs: pending_jobs,
            completed_jobs: completed_jobs,
            failed_jobs: failed_jobs,
            progress: progress(total, pending_jobs, batch.finished_at),
            metadata: batch.metadata.to_h,
            enqueued_at: batch.enqueued_at,
            finished_at: batch.finished_at,
            failed_at: batch.failed_at,
            created_at: batch.created_at
          )
        end
      end

      def self.progress(total, pending, finished_at)
        return finished_at ? 100.0 : 0.0 if total.zero?

        ([ total - pending, 0 ].max * 100.0 / total).round(2)
      end

      def self.status_of(batch)
        if batch.finished_at
          batch.failed_at ? :failed : :completed
        elsif batch.enqueued_at
          :enqueued
        else
          :pending
        end
      end

      private
        def scope
          batches = SolidQueue::Batch
          case @status
          when :pending then batches.where(finished_at: nil, enqueued_at: nil)
          when :enqueued then batches.where(finished_at: nil).where.not(enqueued_at: nil)
          when :completed then batches.where.not(finished_at: nil).where(failed_at: nil)
          when :failed then batches.where.not(failed_at: nil)
          else batches.all
          end
        end
    end

    # One batch and a page of its jobs, newest first.
    class BatchDetail
      def initialize(id, before: nil, after: nil, per_page: nil)
        @id = Integer(id.to_s, exception: false) || raise(NotFound.new("batch #{id} not found"))
        @before = before
        @after = after
        @per_page = SolidQueueAdmin.config.page_size(per_page)
      end

      def call
        Batches.require_support!
        record = SolidQueue::Batch.find_by(id: @id) || raise(NotFound.new("batch #{@id} not found"))

        jobs = SolidQueue::Job.where(batch_id: record.id)
        page = Keyset.page(jobs, SolidQueue::Job.arel_table[:id], before: @before, after: @after, per_page: @per_page) do |ids|
          records = SolidQueue::Job.where(id: ids).index_by(&:id)
          ordered = ids.filter_map { |id| records[id] }
          statuses = Statuses.resolve(ordered)
          ordered.map { |job| Statuses.job_value(job, *statuses.fetch(job.id)) }
        end

        SolidQueueAdmin::BatchDetail.new(batch: Batches.values([ record ]).first, jobs: page)
      end
    end
  end
end

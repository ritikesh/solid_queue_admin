# frozen_string_literal: true

require "test_helper"

class BatchesTest < SolidQueueAdminTest
  def test_batches_are_supported_when_solid_queue_has_them
    assert_equal SolidQueue.const_defined?(:Batch), SolidQueueAdmin.batches_supported?
  end

  def test_lists_batches_by_status_with_progress
    needs_batches!
    running = SolidQueue::Batch.enqueue(description: "running") { 3.times { ReportJob.perform_later } }
    done = SolidQueue::Batch.enqueue(description: "done") { ReportJob.perform_later }
    finish(done.jobs.first)
    finish(running.jobs.order(:id).first)
    fail_job(running.jobs.order(:id).second)

    all = SolidQueueAdmin.batches.items.index_by(&:description)
    assert_equal %w[ done running ], all.keys.sort
    assert_equal :completed, all["done"].status
    assert_equal 100.0, all["done"].progress

    batch = all["running"]
    assert_equal :enqueued, batch.status
    assert_equal 3, batch.total_jobs
    assert_equal 1, batch.pending_jobs
    assert_equal 1, batch.failed_jobs
    assert_equal 1, batch.completed_jobs
    assert_in_delta 66.67, batch.progress

    assert_equal [ "done" ], SolidQueueAdmin.batches(status: :completed).items.map(&:description)
    assert_equal [ "running" ], SolidQueueAdmin.batches(status: "enqueued").items.map(&:description)
    assert_empty SolidQueueAdmin.batches(status: :failed).items
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.batches(status: :lost) }
  end

  def test_batch_detail_pages_its_jobs_with_their_statuses
    needs_batches!
    batch = SolidQueue::Batch.enqueue(description: "three") { 3.times { ReportJob.perform_later } }
    finish(batch.jobs.order(:id).first)

    detail = SolidQueueAdmin.batch(batch.id, per_page: 2)
    assert_equal "three", detail.batch.description
    assert_equal [ :ready, :ready ], detail.jobs.items.map(&:status)
    assert detail.jobs.next_cursor

    rest = SolidQueueAdmin.batch(batch.id, per_page: 2, before: detail.jobs.next_cursor)
    assert_equal [ :finished ], rest.jobs.items.map(&:status)
    assert_equal batch.id, rest.jobs.items.first.batch_id

    assert_raises(SolidQueueAdmin::NotFound) { SolidQueueAdmin.batch(999_999) }
  end

  def test_unsupported_without_batches
    override(SolidQueueAdmin::Queries::Batches, :supported?, false) do
      assert_raises(SolidQueueAdmin::Unsupported) { SolidQueueAdmin.batches }
      assert_raises(SolidQueueAdmin::Unsupported) { SolidQueueAdmin.batch(1) }
    end
  end

  private
    def finish(job)
      job.ready_execution&.destroy!
      job.finished!
    end

    def fail_job(job)
      claim(job)
      job.reload.claimed_execution.failed_with(RuntimeError.new("batch job failed"))
    end
end

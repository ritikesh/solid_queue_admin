# frozen_string_literal: true

require "test_helper"

class JobDetailTest < SolidQueueAdminTest
  def test_a_failed_job_with_its_error_and_backtrace
    job = failed_job(ReportJob, 7, error: ArgumentError.new("bad"))
    detail = SolidQueueAdmin.job(job.id)

    assert_equal job.id, detail.job.id
    assert_equal :failed, detail.job.status
    assert_equal [ 7 ], detail.job.arguments
    assert_equal "ReportJob", detail.serialized["job_class"]
    assert_equal "ArgumentError", detail.error.exception_class
    assert_equal "bad", detail.error.message
    assert_equal "app/jobs/report_job.rb:3:in `perform'", detail.error.backtrace.first
    assert_nil detail.process
    assert_empty detail.attempts
  end

  def test_an_in_progress_job_with_its_process
    process = worker(name: "busy")
    job = in_progress_job(process: process)

    detail = SolidQueueAdmin.job(job.id)
    assert_equal :in_progress, detail.job.status
    assert_equal "busy", detail.process.name
    assert_equal 1, detail.process.claimed_count
  end

  def test_other_attempts_of_the_same_active_job
    first = failed_job
    retry_attempt = enqueue
    retry_attempt.update_columns(active_job_id: first.active_job_id)

    attempts = SolidQueueAdmin.job(retry_attempt.id).attempts
    assert_equal [ [ first.id, :failed ], [ retry_attempt.id, :ready ] ], attempts.map { |a| [ a.id, a.status ] }
  end

  def test_the_recurring_task_that_enqueued_it
    job = enqueue
    SolidQueue::RecurringExecution.create!(job_id: job.id, task_key: "nightly", run_at: Time.current)

    assert_equal "nightly", SolidQueueAdmin.job(job.id).recurring_task_key
  end

  def test_finished_and_missing_jobs
    assert_equal :finished, SolidQueueAdmin.job(finished_job.id).job.status
    assert_raises(SolidQueueAdmin::NotFound) { SolidQueueAdmin.job(999_999) }
    assert_raises(SolidQueueAdmin::NotFound) { SolidQueueAdmin.job("nope") }
  end

  def test_serializes_to_json_types
    job = failed_job
    json = JSON.parse(SolidQueueAdmin.job(job.id).to_json)

    assert_equal "failed", json.dig("job", "status")
    assert_match(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z\z/, json.dig("job", "enqueued_at"))
    assert_equal "RuntimeError", json.dig("error", "exception_class")
    assert_kind_of Array, json["attempts"]
  end
end

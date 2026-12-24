# frozen_string_literal: true

require "test_helper"

class ActionsTest < SolidQueueAdminTest
  def setup
    super
    @calls = []
    SolidQueueAdmin.config.on_action = ->(actor, action, details) { @calls << [ actor, action, details ] }
  end

  def test_retry_one_failed_job_resets_its_counters
    job = failed_job
    job.update!(arguments: job.arguments.merge("executions" => 3))

    result = SolidQueueAdmin.retry_job(job.id, actor: "ops")

    assert_equal [ job.id ], result.job_ids
    assert job.reload.ready?
    assert_equal 0, job.arguments["executions"]
    assert_equal [ [ "ops", :retry, { status: :failed, count: 1, job_ids: [ job.id ], remaining: false } ] ], @calls
  end

  def test_retry_refuses_jobs_that_have_not_failed
    error = assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.retry_job(ready_job.id) }
    assert_equal :not_failed, error.code
    assert_raises(SolidQueueAdmin::NotFound) { SolidQueueAdmin.retry_job(999_999) }
    assert_empty @calls
  end

  def test_retry_by_ids_acts_only_on_failed_ones
    failed = 2.times.map { failed_job }
    ready = ready_job

    result = SolidQueueAdmin.retry_jobs(ids: failed.map(&:id) + [ ready.id ])

    assert_equal failed.map(&:id).sort, result.job_ids.sort
    assert_equal 0, SolidQueue::FailedExecution.count
    assert_equal 3, SolidQueue::ReadyExecution.count
  end

  def test_retry_all_matching_a_filter
    timeouts = 2.times.map { failed_job(error: Timeout::Error.new("slow")) }
    other = failed_job(error: ArgumentError.new("bad"))

    result = SolidQueueAdmin.retry_jobs(filter: { error_class: "Timeout::Error" })

    assert_equal timeouts.map(&:id), result.job_ids
    assert_equal [ other.id ], SolidQueue::FailedExecution.pluck(:job_id)
    assert_equal({ error_class: "Timeout::Error" }, @calls.last[2][:filter])
  end

  def test_bulk_actions_stop_at_max_bulk_in_batches
    SolidQueueAdmin.config.max_bulk = 3
    SolidQueueAdmin.config.batch_size = 2
    5.times { failed_job }

    result = SolidQueueAdmin.retry_jobs(filter: {})
    assert_equal 3, result.count
    assert_predicate result, :remaining?
    assert_equal 2, SolidQueue::FailedExecution.count

    result = SolidQueueAdmin.retry_jobs(filter: {})
    assert_equal 2, result.count
    refute_predicate result, :remaining?

    ids = 5.times.map { failed_job.id }
    result = SolidQueueAdmin.discard_jobs(status: :failed, ids: ids)
    assert_equal ids.first(3), result.job_ids
    assert_predicate result, :remaining?
  end

  def test_bulk_actions_need_ids_or_a_filter
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.retry_jobs }
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.retry_jobs(ids: [ 1 ], filter: {}) }
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.retry_jobs(ids: [ "x" ]) }
  end

  def test_discard_one_job_in_each_discardable_status
    [ failed_job, ready_job, scheduled_job, blocked_job ].each do |job|
      result = SolidQueueAdmin.discard_job(job.id)
      assert_equal [ job.id ], result.job_ids
      refute SolidQueue::Job.exists?(job.id)
    end
    assert_equal %i[ failed ready scheduled blocked ], @calls.map { |_, _, details| details[:status] }
  end

  def test_discard_refuses_in_progress_and_finished_jobs
    error = assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.discard_job(in_progress_job.id) }
    assert_equal :in_progress, error.code
    error = assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.discard_jobs(status: :in_progress, filter: {}) }
    assert_equal :in_progress, error.code
    error = assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.discard_job(finished_job.id) }
    assert_equal :finished, error.code
    assert_empty @calls
  end

  def test_discard_all_scheduled_jobs_of_a_class
    keep = scheduled_job(MailerJob)
    gone = 2.times.map { scheduled_job }

    result = SolidQueueAdmin.discard_jobs(status: :scheduled, filter: { class_name: "ReportJob" })

    assert_equal gone.map(&:id), result.job_ids
    assert_equal [ keep.id ], SolidQueue::Job.pluck(:id)
  end

  def test_pause_and_resume_a_queue
    SolidQueueAdmin.pause_queue("mailers", actor: :me)
    assert SolidQueue::Queue.find_by_name("mailers").paused?

    SolidQueueAdmin.resume_queue("mailers", actor: :me)
    refute SolidQueue::Queue.find_by_name("mailers").paused?

    assert_equal [ [ :me, :pause, { queue: "mailers", count: 0, job_ids: [], remaining: false } ],
                   [ :me, :resume, { queue: "mailers", count: 0, job_ids: [], remaining: false } ] ], @calls
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.pause_queue("") }
  end

  def test_run_a_recurring_task_now
    recurring_task

    result = SolidQueueAdmin.run_recurring_task("nightly_report")

    job = SolidQueue::Job.find(result.job_ids.first)
    assert_equal "ReportJob", job.class_name
    assert_equal "nightly_report", SolidQueue::RecurringExecution.find_by(job_id: job.id).task_key
    assert_equal :run_now, @calls.last[1]
    assert_equal "nightly_report", @calls.last[2][:task]
    assert_raises(SolidQueueAdmin::NotFound) { SolidQueueAdmin.run_recurring_task("missing") }
  end

  def test_clear_finished_jobs_older_than_a_time
    old = finished_job(finished_at: 3.days.ago)
    old_mailer = finished_job(MailerJob, finished_at: 3.days.ago)
    recent = finished_job(finished_at: 1.minute.ago)

    result = SolidQueueAdmin.clear_finished(older_than: 1.day.to_i, class_name: "ReportJob")
    assert_equal 1, result.count
    refute SolidQueue::Job.exists?(old.id)
    assert SolidQueue::Job.exists?(old_mailer.id)

    SolidQueueAdmin.clear_finished(finished_before: 1.day.ago)
    assert_equal [ recent.id ], SolidQueue::Job.pluck(:id)
    assert_equal %i[ clear clear ], @calls.map { |_, action, _| action }

    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.clear_finished(older_than: "soon") }
  end

  def test_clear_finished_is_unsupported_without_solid_queue_support
    override(SolidQueueAdmin::Actions, :clear_supported?, false) do
      assert_raises(SolidQueueAdmin::Unsupported) { SolidQueueAdmin.clear_finished }
    end
  end

  def test_read_only_refuses_every_action
    SolidQueueAdmin.config.read_only = true
    job = failed_job
    recurring_task

    [
      -> { SolidQueueAdmin.retry_job(job.id) },
      -> { SolidQueueAdmin.retry_jobs(filter: {}) },
      -> { SolidQueueAdmin.discard_job(job.id) },
      -> { SolidQueueAdmin.discard_jobs(status: :failed, filter: {}) },
      -> { SolidQueueAdmin.pause_queue("default") },
      -> { SolidQueueAdmin.resume_queue("default") },
      -> { SolidQueueAdmin.run_recurring_task("nightly_report") },
      -> { SolidQueueAdmin.clear_finished }
    ].each { |action| assert_raises(SolidQueueAdmin::ReadOnlyError, &action) }

    assert SolidQueue::FailedExecution.exists?(job_id: job.id)
    assert_empty @calls
  end
end

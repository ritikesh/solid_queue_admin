# frozen_string_literal: true

require "test_helper"

class JobsQueryTest < SolidQueueAdminTest
  def test_lists_each_status_from_its_own_table
    failed = failed_job
    ready = ready_job
    scheduled = scheduled_job
    in_progress = in_progress_job
    blocked = blocked_job
    finished = finished_job

    assert_equal [ failed.id ], ids(:failed)
    assert_equal [ ready.id, ready_job_of(blocked) ].compact.sort.reverse, ids(:ready)
    assert_equal [ scheduled.id ], ids(:scheduled)
    assert_equal [ in_progress.id ], ids(:in_progress)
    assert_equal [ blocked.id ], ids(:blocked)
    assert_equal [ finished.id ], ids(:finished)
  end

  def test_job_values_carry_the_status_details
    failed = failed_job(error: ArgumentError.new("bad input"))
    job = SolidQueueAdmin.jobs(:failed).items.first

    assert_equal failed.id, job.id
    assert_equal :failed, job.status
    assert_equal "ReportJob", job.class_name
    assert_equal "ArgumentError", job.error_class
    assert_equal "bad input", job.error_message
    assert_kind_of Time, job.status_since
    assert_predicate job, :failed?

    process = worker(name: "w-2")
    claimed = in_progress_job(process: process)
    assert_equal process.id, SolidQueueAdmin.jobs(:in_progress).items.find { |item| item.id == claimed.id }.process_id

    blocked = blocked_job
    assert_kind_of Time, SolidQueueAdmin.jobs(:blocked).items.find { |item| item.id == blocked.id }.blocked_until
  end

  def test_arguments_are_the_active_job_arguments
    enqueue(ReportJob, 42, "monthly")

    assert_equal [ 42, "monthly" ], SolidQueueAdmin.jobs(:ready).items.first.arguments
  end

  def test_filters_by_class_and_queue
    report = enqueue(ReportJob)
    mailer = enqueue(MailerJob)
    other_queue = enqueue(ReportJob, queue: "low")

    assert_equal [ mailer.id ], ids(:ready, class_name: "MailerJob")
    assert_equal [ other_queue.id ], ids(:ready, queue_name: "low")
    assert_equal [ report.id ], ids(:ready, class_name: "ReportJob", queue_name: "default")
  end

  def test_filters_jobs_without_a_queue_column_through_the_jobs_table
    low = failed_job(queue: "low")
    failed_job

    assert_equal [ low.id ], ids(:failed, queue_name: "low")
  end

  def test_filters_by_time_ranges
    old = finished_job(finished_at: 3.days.ago)
    recent = finished_job(finished_at: 1.hour.ago)
    old.update_columns(created_at: 3.days.ago)

    assert_equal [ recent.id ], ids(:finished, finished_from: 1.day.ago)
    assert_equal [ old.id ], ids(:finished, finished_to: 2.days.ago)
    assert_equal [ recent.id ], ids(:finished, enqueued_from: 1.day.ago.utc.iso8601)

    soon = scheduled_job
    later = enqueue(ReportJob, wait: 3.days)
    assert_equal [ soon.id ], ids(:scheduled, scheduled_to: 1.day.from_now)
    assert_equal [ later.id ], ids(:scheduled, scheduled_from: (2.days.from_now).strftime("%Y-%m-%dT%H:%M"))
  end

  def test_filters_failed_jobs_by_error_class_and_message
    timeout = failed_job(error: Timeout::Error.new("execution expired"))
    failed_job(error: ArgumentError.new("Wrong Number"))
    wildcard = failed_job(error: RuntimeError.new("100%_done"))

    assert_equal [ timeout.id ], ids(:failed, error_class: "Timeout::Error")
    assert_equal 1, ids(:failed, error_message: "wrong num").size
    assert_equal [ wildcard.id ], ids(:failed, error_message: "0%_d")
    assert_empty ids(:failed, error_message: "0%x")
    assert_empty ids(:failed, error_class: "Timeout::Error", error_message: "number")
  end

  def test_error_filters_apply_only_to_failed_jobs
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.jobs(:ready, filter: { error_class: "X" }) }
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.jobs(:ready, filter: { process_id: 1 }) }
  end

  def test_filters_in_progress_jobs_by_process
    one = worker(name: "one")
    two = worker(name: "two")
    job = in_progress_job(process: one)
    in_progress_job(process: two)

    assert_equal [ job.id ], ids(:in_progress, process_id: one.id.to_s)
  end

  def test_rejects_unknown_statuses_and_bad_values
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.jobs(:lost) }
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.jobs(:ready, filter: { enqueued_from: "yesterday-ish" }) }
    assert_raises(SolidQueueAdmin::InvalidRequest) { SolidQueueAdmin.jobs(:ready, before: "abc") }
  end

  def test_keyset_pagination_newest_first
    jobs = 5.times.map { enqueue }.map(&:id)

    first = SolidQueueAdmin.jobs(:ready, per_page: 2)
    assert_equal jobs.last(2).reverse, first.items.map(&:id)
    assert_nil first.prev_cursor
    assert_equal jobs[3], first.next_cursor

    second = SolidQueueAdmin.jobs(:ready, per_page: 2, before: first.next_cursor)
    assert_equal [ jobs[2], jobs[1] ], second.items.map(&:id)
    assert_equal jobs[1], second.next_cursor
    assert_equal jobs[2], second.prev_cursor

    last = SolidQueueAdmin.jobs(:ready, per_page: 2, before: second.next_cursor)
    assert_equal [ jobs[0] ], last.items.map(&:id)
    assert_nil last.next_cursor

    back = SolidQueueAdmin.jobs(:ready, per_page: 2, after: last.prev_cursor)
    assert_equal [ jobs[2], jobs[1] ], back.items.map(&:id)
    assert_equal jobs[2], back.prev_cursor
    assert_equal jobs[1], back.next_cursor

    newest = SolidQueueAdmin.jobs(:ready, per_page: 2, after: back.prev_cursor)
    assert_equal jobs.last(2).reverse, newest.items.map(&:id)
    assert_nil newest.prev_cursor
  end

  def test_page_size_is_capped
    SolidQueueAdmin.config.max_per_page = 3
    4.times { enqueue }

    assert_equal 3, SolidQueueAdmin.jobs(:ready, per_page: 500).items.size
    assert_equal 3, SolidQueueAdmin.jobs(:ready, per_page: 500).per_page
    assert_equal 1, SolidQueueAdmin.jobs(:ready, per_page: 0).per_page
  end

  private
    def ids(status, **filter)
      SolidQueueAdmin.jobs(status, filter: filter).items.map(&:id)
    end

    # blocked_job enqueues one LimitedJob that becomes ready before the second one is blocked.
    def ready_job_of(blocked)
      SolidQueue::Job.where(class_name: "LimitedJob").where.not(id: blocked.id).pick(:id)
    end
end

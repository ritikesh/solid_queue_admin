# frozen_string_literal: true

require "test_helper"

class SummariesTest < SolidQueueAdminTest
  def test_counts_per_status
    2.times { failed_job }
    ready_job
    scheduled_job
    in_progress_job
    blocked_job
    finished_job

    counts = SolidQueueAdmin.counts
    assert_equal({ failed: 2, in_progress: 1, blocked: 1, scheduled: 1, ready: 2, finished: 1 }, counts.to_h)
    assert_equal 2, counts[:failed]
  end

  def test_error_groups_count_and_show_the_latest_failure
    failed_job(error: Timeout::Error.new("first"))
    latest = failed_job(error: Timeout::Error.new("second"))
    failed_job(error: ArgumentError.new("only"))

    groups = SolidQueueAdmin.error_groups
    assert_equal [ "Timeout::Error", "ArgumentError" ], groups.map(&:error_class)

    timeout = groups.first
    assert_equal 2, timeout.count
    assert_equal latest.id, timeout.latest_job_id
    assert_equal "second", timeout.latest_message
    assert_kind_of Time, timeout.latest_at
  end

  def test_error_groups_take_filters
    failed_job(MailerJob, error: Timeout::Error.new("smtp timed out"))
    failed_job(error: Timeout::Error.new("db timed out"))
    failed_job(error: ArgumentError.new("nope"))

    assert_equal [ [ "Timeout::Error", 1 ] ], SolidQueueAdmin.error_groups(filter: { class_name: "MailerJob" }).map { |g| [ g.error_class, g.count ] }
    assert_equal [ "Timeout::Error" ], SolidQueueAdmin.error_groups(filter: { error_message: "TIMED" }).map(&:error_class)
    assert_equal [ 2 ], SolidQueueAdmin.error_groups(filter: { error_message: "timed" }).map(&:count)
  end

  def test_queues_with_size_latency_and_pauses
    old = enqueue
    old.ready_execution.update_columns(created_at: 90.seconds.ago)
    enqueue
    enqueue(MailerJob)
    SolidQueue::Queue.find_by_name("mailers").pause
    SolidQueue::Pause.create!(queue_name: "idle")

    queues = SolidQueueAdmin.queues.index_by(&:name)
    assert_equal %w[ default idle mailers ], queues.keys

    assert_equal 2, queues["default"].size
    assert_in_delta 90, queues["default"].latency, 2
    refute_predicate queues["default"], :paused?
    assert_predicate queues["mailers"], :paused?
    assert_equal 0, queues["idle"].size
    assert_equal 0, queues["idle"].latency
    assert_nil queues["idle"].oldest_enqueued_at
  end

  def test_processes_alive_dead_and_claimed
    supervisor = SolidQueue::Process.create!(kind: "Supervisor", name: "sup", pid: 1, hostname: "h", last_heartbeat_at: Time.current)
    alive = worker(name: "alive", supervisor: supervisor)
    dead = worker(name: "dead", heartbeat: 1.hour.ago)
    2.times { in_progress_job(process: alive) }

    processes = SolidQueueAdmin.processes.index_by(&:name)
    assert_predicate processes["alive"], :alive?
    refute_predicate processes["dead"], :alive?
    assert_equal 2, processes["alive"].claimed_count
    assert_equal 0, processes["dead"].claimed_count
    assert_equal supervisor.id, processes["alive"].supervisor_id
    assert_equal "Worker", processes["alive"].kind
    assert_equal 3, processes["alive"].metadata["thread_pool_size"]
    assert_equal dead.id, processes["dead"].id
  end

  def test_recurring_tasks_with_last_and_next_run
    task = recurring_task
    recurring_task("hourly", schedule: "every hour")
    run_at = 2.hours.ago.change(usec: 0)
    job = enqueue
    SolidQueue::RecurringExecution.create!(job_id: job.id, task_key: task.key, run_at: run_at)

    tasks = SolidQueueAdmin.recurring_tasks.index_by(&:key)
    assert_equal %w[ hourly nightly_report ], tasks.keys
    assert_equal run_at, tasks["nightly_report"].last_enqueued_at
    assert_nil tasks["hourly"].last_enqueued_at
    assert_operator tasks["hourly"].next_time, :>, Time.current
    assert_equal "ReportJob", tasks["nightly_report"].class_name
    assert_equal [ 1 ], tasks["nightly_report"].arguments
    assert tasks["nightly_report"].static
  end
end

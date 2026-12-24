# frozen_string_literal: true

require "test_helper"
require "solid_queue_admin/app"

class AppTest < SolidQueueAdminTest
  include Rack::Test::Methods

  def app
    Rack::URLMap.new("/admin/jobs" => SolidQueueAdmin::App)
  end

  def setup
    super
    @actions = []
    SolidQueueAdmin.configure do |config|
      config.authorize = ->(request) { request.get_header("HTTP_X_ADMIN") != "no" }
      config.on_action = ->(request, action, details) { @actions << [ request, action, details ] }
    end
  end

  # --- authorization ---

  def test_refuses_everything_until_authorize_is_configured
    SolidQueueAdmin.config.authorize = nil

    get "/admin/jobs/api/counts"
    assert_equal 403, last_response.status
    assert_equal "forbidden", json["error"]
    assert_match(/authorize/, json["message"])

    get "/admin/jobs/errors", {}, "HTTP_ACCEPT" => "text/html"
    assert_equal 403, last_response.status
    assert_match "Access refused", last_response.body
  end

  def test_authorize_receives_the_request
    get "/admin/jobs/api/counts", {}, "HTTP_X_ADMIN" => "no"
    assert_equal 403, last_response.status

    get "/admin/jobs/api/counts"
    assert_equal 200, last_response.status
  end

  def test_refused_actions_do_nothing
    job = failed_job
    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, "HTTP_X_ADMIN" => "no"

    assert_equal 403, last_response.status
    assert SolidQueue::FailedExecution.exists?(job_id: job.id)
  end

  # --- JSON reads ---

  def test_json_reads
    failed = failed_job(error: Timeout::Error.new("slow"))
    ready_job
    recurring_task

    get "/admin/jobs/api/counts"
    assert_equal 1, json["failed"]
    assert_equal "application/json; charset=utf-8", last_response.content_type

    get "/admin/jobs/api/jobs/failed", error_class: "Timeout::Error", per_page: "10"
    assert_equal [ failed.id ], json["items"].map { |item| item["id"] }
    assert_equal 10, json["per_page"]
    assert_nil json["next_cursor"]

    get "/admin/jobs/api/jobs/#{failed.id}"
    assert_equal "slow", json.dig("error", "message")

    get "/admin/jobs/api/errors"
    assert_equal [ [ "Timeout::Error", 1 ] ], json["items"].map { |group| [ group["error_class"], group["count"] ] }

    get "/admin/jobs/api/queues"
    assert_equal [ "default" ], json["items"].map { |queue| queue["name"] }

    get "/admin/jobs/api/processes"
    assert_equal [ true ], json["items"].map { |process| process["alive"] }

    get "/admin/jobs/api/recurring_tasks"
    assert_equal [ "nightly_report" ], json["items"].map { |task| task["key"] }

    get "/admin/jobs/api/batches"
    if SolidQueueAdmin.batches_supported?
      assert_equal [], json["items"]
    else
      assert_equal [ 422, "unsupported" ], [ last_response.status, json["error"] ]
    end
  end

  def test_json_errors
    get "/admin/jobs/api/jobs/999999"
    assert_equal 404, last_response.status
    assert_equal "not_found", json["error"]

    get "/admin/jobs/api/jobs/failed", enqueued_from: "not a time"
    assert_equal 422, last_response.status
    assert_equal "invalid", json["error"]

    get "/admin/jobs/api/nothing"
    assert_equal 404, last_response.status

    get "/admin/jobs/api/jobs/retry"
    assert_equal 422, last_response.status

    post "/admin/jobs/api/queues"
    assert_equal 405, last_response.status

    get "/admin/jobs/jobs/failed?class_name[]=a&class_name[x]=b"
    assert_equal 400, last_response.status
  end

  # --- JSON actions ---

  def test_json_actions_call_on_action_with_the_request
    job = failed_job

    post "/admin/jobs/api/jobs/#{job.id}/retry"
    assert_equal 200, last_response.status
    assert_equal({ "action" => "retry", "count" => 1, "job_ids" => [ job.id ], "remaining" => false, "details" => { "status" => "failed" } }, json)

    request, action, details = @actions.last
    assert_kind_of Rack::Request, request
    assert_equal :retry, action
    assert_equal [ job.id ], details[:job_ids]
  end

  def test_json_bulk_actions_take_a_json_body
    jobs = 2.times.map { failed_job }

    post "/admin/jobs/api/jobs/discard", JSON.generate(status: "failed", ids: jobs.map(&:id)), "CONTENT_TYPE" => "application/json"
    assert_equal 200, last_response.status
    assert_equal jobs.map(&:id), json["job_ids"]

    more = 2.times.map { failed_job(MailerJob) }
    failed_job
    post "/admin/jobs/api/jobs/retry", all: "1", class_name: "MailerJob"
    assert_equal more.map(&:id), json["job_ids"]

    post "/admin/jobs/api/jobs/retry"
    assert_equal 422, last_response.status
    assert_equal "no_selection", json["error"]
  end

  def test_json_queue_task_and_clear_actions
    recurring_task("report/daily")
    finished_job(finished_at: 2.days.ago)

    post "/admin/jobs/api/queues/low%20priority/pause"
    assert_equal({ "queue" => "low priority" }, json["details"])
    assert SolidQueue::Queue.find_by_name("low priority").paused?

    post "/admin/jobs/api/queues/low%20priority/resume"
    refute SolidQueue::Queue.find_by_name("low priority").paused?

    post "/admin/jobs/api/recurring_tasks/#{ERB::Util.url_encode("report/daily")}/run"
    assert_equal 200, last_response.status, last_response.body
    assert_equal 1, json["count"]

    post "/admin/jobs/api/finished/clear", older_than: "86400"
    assert_equal 1, json["count"]
    assert_equal %i[ pause resume run_now clear ], @actions.map { |_, action, _| action }
  end

  def test_read_only_refuses_actions
    SolidQueueAdmin.config.read_only = true
    job = failed_job

    post "/admin/jobs/api/jobs/#{job.id}/retry"
    assert_equal 403, last_response.status
    assert_equal "read_only", json["error"]

    get "/admin/jobs/jobs/failed"
    assert_equal 200, last_response.status
    refute_match "Retry selected", last_response.body
    refute_match "<form method=\"post\"", last_response.body
    assert_match "Read-only", last_response.body
  end

  # --- CSRF ---

  def test_cross_site_requests_are_refused
    job = failed_job

    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, "HTTP_SEC_FETCH_SITE" => "cross-site"
    assert_equal 403, last_response.status
    assert_equal "csrf", json["error"]

    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, "HTTP_SEC_FETCH_SITE" => "same-site"
    assert_equal 403, last_response.status

    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, "HTTP_ORIGIN" => "https://evil.example"
    assert_equal 403, last_response.status

    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, "HTTP_ORIGIN" => "null"
    assert_equal 403, last_response.status
    assert SolidQueue::FailedExecution.exists?(job_id: job.id)

    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, "HTTP_ORIGIN" => "http://example.org", "HTTP_SEC_FETCH_SITE" => "same-origin"
    assert_equal 200, last_response.status
  end

  def test_allowed_origins
    SolidQueueAdmin.config.allowed_origins = [ "https://admin.example.com" ]
    job = failed_job

    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, "HTTP_ORIGIN" => "https://admin.example.com"
    assert_equal 200, last_response.status
  end

  def test_session_token_is_required_with_cookies
    session = {}
    job = failed_job
    env = { "rack.session" => session, "HTTP_COOKIE" => "session=abc" }

    get "/admin/jobs/api/csrf", {}, env
    token = json["token"]
    assert_equal token, session[SolidQueueAdmin::Web::Csrf::SESSION_KEY]

    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, env
    assert_equal 403, last_response.status

    post "/admin/jobs/api/jobs/#{job.id}/retry", { "_csrf" => "wrong" }, env
    assert_equal 403, last_response.status

    post "/admin/jobs/api/jobs/#{job.id}/retry", {}, env.merge("HTTP_X_CSRF_TOKEN" => token)
    assert_equal 200, last_response.status

    job = failed_job
    post "/admin/jobs/jobs/#{job.id}/retry", { "_csrf" => token, "return_to" => "/errors" }, env
    assert_equal 303, last_response.status
  end

  def test_pages_carry_the_session_token_in_forms
    session = {}
    failed_job

    get "/admin/jobs/jobs/failed", {}, "rack.session" => session
    token = session[SolidQueueAdmin::Web::Csrf::SESSION_KEY]
    assert token
    assert_includes last_response.body, %(<meta name="csrf-token" content="#{token}">)
    assert_includes last_response.body, %(name="_csrf" value="#{token}")
  end

  # --- HTML ---

  def test_every_page_renders
    failed = failed_job(error: Timeout::Error.new("slow"))
    ready_job
    scheduled_job
    in_progress_job
    blocked_job
    finished_job
    recurring_task
    paths = %w[ / /errors /jobs/failed /jobs/in_progress /jobs/blocked /jobs/scheduled /jobs/ready /jobs/finished
                /queues /processes /recurring_tasks /batches ] + [ "/jobs/#{failed.id}" ]
    if SolidQueueAdmin.batches_supported?
      batch = SolidQueue::Batch.enqueue(description: "nightly") { ReportJob.perform_later }
      paths += [ "/batches/#{batch.id}", "/batches?status=completed" ]
    end
    paths.each do |path|
      get "/admin/jobs#{path}"
      assert_equal 200, last_response.status, "#{path}: #{last_response.body[0, 300]}"
      assert_equal "text/html; charset=utf-8", last_response.content_type
      assert_includes last_response.body, %(href="/admin/jobs/assets/app.css?v=)
    end
  end

  def test_empty_pages_keep_their_filters_and_tabs
    get "/admin/jobs/jobs/failed", class_name: "Nope"
    assert_includes last_response.body, "No failed jobs match"
    assert_includes last_response.body, %(name="class_name" value="Nope")
    assert_includes last_response.body, "By error class"

    needs_batches!
    get "/admin/jobs/batches"
    %w[ All Pending Enqueued Completed Failed ].each { |label| assert_includes last_response.body, ">#{label}</a>" }
  end

  def test_html_is_escaped
    job = failed_job(error: RuntimeError.new("<script>alert(1)</script>"))
    job.update_columns(queue_name: %(q"><img src=x onerror=alert(1)>))

    get "/admin/jobs/jobs/#{job.id}"
    refute_includes last_response.body, "<script>alert(1)</script>"
    assert_includes last_response.body, "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute_includes last_response.body, %(<img src=x)

    get "/admin/jobs/jobs/failed", class_name: %("><script>x</script>)
    refute_includes last_response.body, "<script>x</script>"
  end

  def test_html_actions_redirect_back_with_a_message
    job = failed_job

    post "/admin/jobs/jobs/retry", "ids" => [ job.id.to_s ], "return_to" => "/jobs/failed?queue_name=default"
    assert_equal 303, last_response.status
    assert_equal "/admin/jobs/jobs/failed?queue_name=default&flash=retry&count=1", last_response.location

    get last_response.location
    assert_includes last_response.body, "Retried 1 job."

    post "/admin/jobs/jobs/#{job.id}/retry", "return_to" => "//evil.example/x"
    assert_equal "/admin/jobs/?alert=not_failed", last_response.location

    post "/admin/jobs/jobs/discard", "status" => "failed", "return_to" => "https://evil.example"
    assert_equal "/admin/jobs/?alert=no_selection", last_response.location
    get last_response.location
    assert_includes last_response.body, "Choose at least one job first."
  end

  def test_html_not_found
    get "/admin/jobs/jobs/999999"
    assert_equal 404, last_response.status
    assert_includes last_response.body, "Not found"

    get "/admin/jobs/nowhere"
    assert_equal 404, last_response.status
  end

  def test_ui_can_be_turned_off
    SolidQueueAdmin.config.ui = false

    get "/admin/jobs/errors"
    assert_equal 404, last_response.status

    get "/admin/jobs/api/counts"
    assert_equal 200, last_response.status
  end

  # --- headers & assets ---

  def test_security_headers
    get "/admin/jobs/queues"
    csp = last_response.headers["content-security-policy"]
    assert_includes csp, "default-src 'none'"
    assert_includes csp, "script-src 'self'"
    assert_includes csp, "frame-ancestors 'none'"
    refute_includes csp, "unsafe-inline"
    assert_equal "DENY", last_response.headers["x-frame-options"]
    assert_equal "nosniff", last_response.headers["x-content-type-options"]
    assert_equal "no-store", last_response.headers["cache-control"]
    refute_match(/<script>|<style|style="/, last_response.body)

    SolidQueueAdmin.config.frame_ancestors = "'self'"
    get "/admin/jobs/queues"
    assert_equal "SAMEORIGIN", last_response.headers["x-frame-options"]

    SolidQueueAdmin.config.frame_ancestors = "https://admin.example.com"
    get "/admin/jobs/queues"
    assert_nil last_response.headers["x-frame-options"]
    assert_includes last_response.headers["content-security-policy"], "frame-ancestors https://admin.example.com"
  end

  def test_serves_its_own_assets
    get "/admin/jobs/assets/app.css"
    assert_equal 200, last_response.status
    assert_equal "text/css; charset=utf-8", last_response.content_type
    assert_equal "no-cache", last_response.headers["cache-control"]

    digest = SolidQueueAdmin::Web::Assets.digest("app.js")
    get "/admin/jobs/assets/app.js", v: digest
    assert_includes last_response.headers["cache-control"], "immutable"

    get "/admin/jobs/assets/../app.rb"
    assert_equal 404, last_response.status
  end

  def test_head_requests
    head "/admin/jobs/queues"
    assert_equal 200, last_response.status
    assert_empty last_response.body
  end

  private
    def json = JSON.parse(last_response.body)
end

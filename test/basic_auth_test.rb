# frozen_string_literal: true

require "test_helper"
require "base64"
require "solid_queue_admin/app"

class BasicAuthTest < SolidQueueAdminTest
  include Rack::Test::Methods

  def app = Rack::URLMap.new("/jobs" => SolidQueueAdmin::App)

  def setup
    super
    SolidQueueAdmin.config.authorize = SolidQueueAdmin.basic_auth("admin", "s3cret", realm: %(Jobs "here"))
  end

  def credentials(username, password) = { "HTTP_AUTHORIZATION" => "Basic #{Base64.strict_encode64("#{username}:#{password}")}" }

  def test_asks_for_credentials_with_a_challenge
    get "/jobs/api/counts"
    assert_equal 401, last_response.status
    assert_equal %(Basic realm="Jobs here", charset="UTF-8"), last_response.headers["www-authenticate"]
    assert_equal "unauthorized", JSON.parse(last_response.body)["error"]

    get "/jobs/", {}, "HTTP_ACCEPT" => "text/html"
    assert_equal 401, last_response.status
    assert_match "Sign in to use this dashboard.", last_response.body
  end

  def test_lets_in_the_right_username_and_password_only
    get "/jobs/api/counts", {}, credentials("admin", "s3cret")
    assert_equal 200, last_response.status

    [ %w[admin wrong], %w[root s3cret], [ "admin", "" ] ].each do |username, password|
      get "/jobs/api/counts", {}, credentials(username, password)
      assert_equal 401, last_response.status, "#{username}:#{password}"
    end

    get "/jobs/api/counts", {}, "HTTP_AUTHORIZATION" => "Bearer s3cret"
    assert_equal 401, last_response.status
  end

  def test_names_the_prompt_solid_queue_unless_told_otherwise
    SolidQueueAdmin.config.authorize = SolidQueueAdmin.basic_auth("admin", "s3cret")

    get "/jobs/api/counts"
    assert_equal %(Basic realm="Solid Queue", charset="UTF-8"), last_response.headers["www-authenticate"]
  end

  def test_acts_for_a_client_signed_in_and_calls_on_action
    actions = []
    SolidQueueAdmin.config.on_action = ->(actor, action, details) { actions << [ actor, action, details ] }
    job = failed_job

    post "/jobs/api/jobs/#{job.id}/retry", {}, credentials("admin", "s3cret")
    assert_equal 200, last_response.status
    assert_equal [ :retry ], actions.map { |call| call[1] }

    post "/jobs/api/jobs/#{failed_job.id}/retry"
    assert_equal 401, last_response.status
    assert_equal 1, actions.size
  end

  # The browser sends Basic credentials with every request once given, as it does cookies, so a page
  # on another site could post with them: fetch metadata and Origin refuse it.
  def test_refuses_another_site_posting_with_the_browsers_credentials
    job = failed_job
    signed_in = credentials("admin", "s3cret")

    post "/jobs/api/jobs/#{job.id}/retry", {}, signed_in.merge("HTTP_SEC_FETCH_SITE" => "cross-site")
    assert_equal 403, last_response.status
    post "/jobs/jobs/#{job.id}/retry", {}, signed_in.merge("HTTP_ORIGIN" => "https://evil.example", "HTTP_ACCEPT" => "text/html")
    assert_equal 403, last_response.status
    assert_equal :failed, SolidQueueAdmin.job(job.id).job.status

    post "/jobs/jobs/#{job.id}/retry", {}, signed_in.merge("HTTP_SEC_FETCH_SITE" => "same-origin", "HTTP_ORIGIN" => "http://example.org")
    assert_includes [ 302, 303 ], last_response.status
    refute_equal :failed, SolidQueueAdmin.job(job.id).job.status
  end

  def test_refuses_to_be_set_up_without_a_password
    assert_raises(ArgumentError) { SolidQueueAdmin.basic_auth("admin", "") }
    assert_raises(ArgumentError) { SolidQueueAdmin.basic_auth("", "s3cret") }
    assert_raises(ArgumentError) { SolidQueueAdmin.basic_auth("admin", nil) }
  end
end

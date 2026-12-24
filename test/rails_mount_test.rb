# frozen_string_literal: true

require "test_helper"

# Mounted in a Rails app's routes, behind Rails' cookie session.
class RailsMountTest < SolidQueueAdminTest
  include Rack::Test::Methods

  def app = Rails.application

  def setup
    super
    SolidQueueAdmin.config.authorize = ->(_request) { true }
  end

  def test_pages_and_actions_through_the_rails_router_and_session
    job = failed_job

    get "/ops/jobs/jobs/failed"
    assert_equal 200, last_response.status
    assert_includes last_response.body, %(href="/ops/jobs/jobs/#{job.id}")
    token = last_response.body[/name="_csrf" value="([^"]+)"/, 1]
    assert token, "the page's forms carry a CSRF token from the Rails session"

    post "/ops/jobs/jobs/#{job.id}/retry", "return_to" => "/errors"
    assert_equal 403, last_response.status

    post "/ops/jobs/jobs/#{job.id}/retry", "_csrf" => token, "return_to" => "/errors"
    assert_equal 303, last_response.status
    assert_equal "/ops/jobs/errors?flash=retry&count=1", last_response.location
    refute SolidQueue::FailedExecution.exists?(job_id: job.id)
  end
end

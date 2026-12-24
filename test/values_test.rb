# frozen_string_literal: true

require "test_helper"

class ValuesTest < SolidQueueAdminTest
  def test_filter_from_params
    filter = SolidQueueAdmin::Filter.build("class_name" => " ReportJob ", "queue_name" => "", "enqueued_from" => "2026-01-31T09:30", "ignored" => "x")

    assert_equal "ReportJob", filter.class_name
    assert_nil filter.queue_name
    assert_equal Time.utc(2026, 1, 31, 9, 30), filter.enqueued_from
    assert_equal({ "class_name" => "ReportJob", "enqueued_from" => "2026-01-31T09:30:00" }, filter.to_params.transform_keys(&:to_s))
    assert_predicate SolidQueueAdmin::Filter.build(nil), :empty?
    assert_same filter, SolidQueueAdmin::Filter.build(filter)
  end

  def test_filter_times_with_zones_become_utc
    filter = SolidQueueAdmin::Filter.build(finished_to: "2026-01-31T10:00:00+02:00")
    assert_equal Time.utc(2026, 1, 31, 8), filter.finished_to
  end

  def test_serializes_times_symbols_and_nested_values
    page = SolidQueueAdmin::Page.new(items: [ SolidQueueAdmin::ErrorGroup.new(error_class: "E", count: 1, latest_at: Time.utc(2026, 1, 2, 3, 4, 5), latest_job_id: 1, latest_message: nil) ],
                                     next_cursor: nil, prev_cursor: nil, per_page: 25)

    assert_equal({ "items" => [ { "error_class" => "E", "count" => 1, "latest_at" => "2026-01-02T03:04:05.000Z", "latest_job_id" => 1, "latest_message" => nil } ],
                   "next_cursor" => nil, "prev_cursor" => nil, "per_page" => 25 }, JSON.parse(page.to_json))
  end

  def test_configuration_page_size
    config = SolidQueueAdmin::Configuration.new
    assert_equal 25, config.page_size(nil)
    assert_equal 10, config.page_size("10")
    assert_equal 100, config.page_size(1_000)
    assert_equal 25, config.page_size("lots")
    refute config.read_only?
    assert config.ui?
    assert_nil config.authorize
  end
end

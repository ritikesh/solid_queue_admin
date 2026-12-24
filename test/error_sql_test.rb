# frozen_string_literal: true

require "test_helper"

class ErrorSqlTest < SolidQueueAdminTest
  def test_extracts_from_the_sqlite_json_text
    failed_job(error: Timeout::Error.new("took too long"))

    relation = SolidQueue::FailedExecution.all
    assert_equal [ "Timeout::Error" ], relation.pluck(SolidQueueAdmin::ErrorSql.extract(:exception_class))
    assert_equal [ "took too long" ], relation.pluck(SolidQueueAdmin::ErrorSql.extract(:message))
  end

  def test_sql_for_each_adapter
    table = column

    assert_equal "(CAST(#{table} AS json) ->> 'exception_class')", sql(:exception_class, "PostgreSQL")
    assert_equal "JSON_UNQUOTE(JSON_EXTRACT(#{table}, '$.message'))", sql(:message, "Mysql2")
    assert_equal "JSON_UNQUOTE(JSON_EXTRACT(#{table}, '$.message'))", sql(:message, "Trilogy")
    assert_equal "json_extract(#{table}, '$.message')", sql(:message, "SQLite")
    assert_raises(SolidQueueAdmin::Unsupported) { sql(:message, "Oracle") }
    assert_raises(ArgumentError) { SolidQueueAdmin::ErrorSql.extract("backtrace) OR 1=1 --") }
  end

  def test_conditions_bind_their_values
    condition, value = SolidQueueAdmin::ErrorSql.contains(:message, "50%_off\\", adapter: "PostgreSQL")
    assert_equal "LOWER((CAST(#{column} AS json) ->> 'message')) LIKE ?", condition
    assert_equal "%50\\%\\_off\\\\%", value

    condition, = SolidQueueAdmin::ErrorSql.contains(:message, "x", adapter: "SQLite")
    assert condition.end_with?("LIKE ? ESCAPE '\\'")

    condition, value = SolidQueueAdmin::ErrorSql.equals(:exception_class, "Net::ReadTimeout' OR '1'='1", adapter: "Mysql2")
    assert condition.end_with?(" = ?")
    assert_equal "Net::ReadTimeout' OR '1'='1", value
  end

  def test_hostile_filter_values_are_just_text
    failed_job(error: Timeout::Error.new("normal"))

    assert_empty SolidQueueAdmin.jobs(:failed, filter: { error_class: "x' OR '1'='1" }).items
    assert_empty SolidQueueAdmin.jobs(:failed, filter: { error_message: "') OR 1=1 --" }).items
  end

  private
    def sql(attribute, adapter) = SolidQueueAdmin::ErrorSql.extract(attribute, adapter: adapter).to_s

    # The error column, quoted as the database the tests run on quotes it.
    def column
      connection = SolidQueue::FailedExecution.connection
      "#{connection.quote_table_name('solid_queue_failed_executions')}.#{connection.quote_column_name('error')}"
    end
end

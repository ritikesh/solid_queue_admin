# frozen_string_literal: true

module SolidQueueAdmin
  # Solid Queue stores a failed job's error as JSON text in solid_queue_failed_executions.error:
  # {"exception_class": "...", "message": "...", "backtrace": [...]}. These fragments read one attribute
  # with the database's own JSON functions so failed jobs can be grouped and filtered in SQL.
  #
  # Only the attribute names below are ever placed in SQL, and they are constants; every value compared
  # against them is a bound parameter.
  module ErrorSql
    ATTRIBUTES = %w[ exception_class message ].freeze

    module_function

    # A SQL expression for one attribute of the error, for the connection's adapter.
    def extract(attribute, adapter: adapter_name)
      attribute = attribute.to_s
      raise ArgumentError, "unknown error attribute #{attribute}" unless ATTRIBUTES.include?(attribute)

      column = "#{model.quoted_table_name}.#{model.connection_pool.with_connection { |c| c.quote_column_name("error") }}"

      sql = case family(adapter)
      when :postgresql then "(CAST(#{column} AS json) ->> '#{attribute}')"
      when :mysql then "JSON_UNQUOTE(JSON_EXTRACT(#{column}, '$.#{attribute}'))"
      when :sqlite then "json_extract(#{column}, '$.#{attribute}')"
      end

      Arel.sql(sql)
    end

    # A condition: the attribute equals the value.
    def equals(attribute, value, adapter: adapter_name)
      [ "#{extract(attribute, adapter: adapter)} = ?", value.to_s ]
    end

    # A condition: the attribute contains the text, ignoring case. LIKE wildcards in the text match
    # literally.
    def contains(attribute, text, adapter: adapter_name)
      pattern = "%#{model.sanitize_sql_like(text.to_s.downcase)}%"
      # SQLite's LIKE has no default escape character; PostgreSQL and MySQL default to the backslash
      # that sanitize_sql_like uses.
      escape = family(adapter) == :sqlite ? " ESCAPE '\\'" : ""

      [ "LOWER(#{extract(attribute, adapter: adapter)}) LIKE ?#{escape}", pattern ]
    end

    def family(adapter)
      case adapter.to_s
      when /postg/i then :postgresql
      when /mysql|trilogy|maria/i then :mysql
      when /sqlite/i then :sqlite
      else raise Unsupported.new("solid_queue_admin can't read errors on the #{adapter} adapter")
      end
    end

    def adapter_name
      model.connection_pool.with_connection(&:adapter_name)
    end

    def model = SolidQueue::FailedExecution
  end
end

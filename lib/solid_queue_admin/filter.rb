# frozen_string_literal: true

module SolidQueueAdmin
  # Narrows a job list. Every attribute is optional; nil means "any".
  #
  #   class_name     - exact job class, e.g. "ReportJob"
  #   queue_name     - exact queue name
  #   error_class    - exact exception class of a failed job, e.g. "Net::ReadTimeout" (failed only)
  #   error_message  - text the failed job's error message contains, case-insensitive (failed only)
  #   process_id     - the process holding an in-progress job (in_progress only)
  #   enqueued_from, enqueued_to   - the job's created_at range
  #   scheduled_from, scheduled_to - the job's scheduled_at range
  #   finished_from, finished_to   - the job's finished_at range (finished only)
  #
  # Ranges are inclusive at both ends. Times may be Time objects or strings ("2026-01-31T09:30",
  # ISO 8601 with or without a zone; a string without a zone is read as UTC).
  Filter = Data.define(
    :class_name, :queue_name, :error_class, :error_message, :process_id,
    :enqueued_from, :enqueued_to, :scheduled_from, :scheduled_to, :finished_from, :finished_to
  ) do
    include Serializable

    def self.time_attributes = %i[ enqueued_from enqueued_to scheduled_from scheduled_to finished_from finished_to ]

    def self.build(value = nil)
      return value if value.is_a?(self)

      params = (value || {}).to_h.transform_keys(&:to_sym)
      new(**members.to_h { |name| [ name, cast(name, params[name]) ] })
    end

    def self.cast(name, value)
      value = value.strip if value.is_a?(String)
      return nil if value.nil? || value == ""

      if time_attributes.include?(name)
        parse_time(value, name)
      elsif name == :process_id
        Integer(value.to_s, exception: false) || raise(InvalidRequest.new("process_id must be an integer", code: :invalid))
      else
        value.to_s
      end
    end

    def self.parse_time(value, name)
      return value.to_time.utc if value.respond_to?(:to_time) && !value.is_a?(String)

      time = ActiveSupport::TimeZone["UTC"].parse(value.to_s) rescue nil
      time&.utc || raise(InvalidRequest.new("#{name} is not a valid time", code: :invalid))
    end

    def initialize(class_name: nil, queue_name: nil, error_class: nil, error_message: nil, process_id: nil,
                   enqueued_from: nil, enqueued_to: nil, scheduled_from: nil, scheduled_to: nil,
                   finished_from: nil, finished_to: nil)
      super
    end

    def empty? = to_h.values.all?(&:nil?)

    # The filter as query parameters, for links that keep it.
    def to_params
      to_h.compact.transform_values do |value|
        value.is_a?(Time) ? value.utc.strftime("%Y-%m-%dT%H:%M:%S") : value.to_s
      end
    end
  end
end

# frozen_string_literal: true

module SolidQueueAdmin
  # Every error the API raises carries a stable `code` (a Symbol) for programs and translations.
  class Error < StandardError
    attr_reader :code

    def initialize(message = nil, code: self.class.default_code)
      @code = code
      super(message)
    end

    def self.default_code = :error
  end

  class NotFound < Error
    def self.default_code = :not_found
  end

  class ReadOnlyError < Error
    def self.default_code = :read_only
  end

  class Unsupported < Error
    def self.default_code = :unsupported
  end

  class InvalidRequest < Error
    def self.default_code = :invalid
  end

  class Configuration
    # ->(request) { true or false }. Nil (the default) refuses every request: the app is closed until
    # the host says who may use it.
    attr_accessor :authorize

    # ->(actor, action, details) { }. Called after every successful action. From the Rack app the actor
    # is the Rack::Request; from the Ruby API it is whatever `actor:` was given (nil by default).
    attr_accessor :on_action

    # When true, every action is refused and the dashboard shows no action controls.
    attr_accessor :read_only

    # The most jobs one bulk action (all matching a filter, or a list of ids) acts on.
    attr_accessor :max_bulk

    # Jobs acted on per database batch inside a bulk action.
    attr_accessor :batch_size

    # The default and the largest page size.
    attr_accessor :per_page, :max_per_page

    # Serve the HTML dashboard. When false only the JSON API (under /api) is served.
    attr_accessor :ui

    # Content-Security-Policy frame-ancestors. "'none'" (default) also sends X-Frame-Options: DENY,
    # "'self'" sends SAMEORIGIN; any other value (e.g. "https://admin.example.com") sends no X-Frame-Options.
    attr_accessor :frame_ancestors

    # Extra origins accepted on unsafe requests besides the request's own, e.g. behind a proxy that
    # rewrites the Host header: [ "https://admin.example.com" ].
    attr_accessor :allowed_origins

    # Shown in the dashboard's header and title.
    attr_accessor :title

    # Seconds between refreshes when the dashboard's auto-refresh is on.
    attr_accessor :refresh_interval

    def initialize
      @authorize = nil
      @on_action = nil
      @read_only = false
      @max_bulk = 1_000
      @batch_size = 100
      @per_page = 25
      @max_per_page = 100
      @ui = true
      @frame_ancestors = "'none'"
      @allowed_origins = []
      @title = "Solid Queue"
      @refresh_interval = 5
    end

    def read_only? = !!read_only
    def ui? = !!ui

    def page_size(requested)
      size = Integer(requested.presence || per_page, exception: false) || per_page
      size.clamp(1, max_per_page)
    end
  end

  class << self
    def config
      @config ||= Configuration.new
    end

    def configure
      yield config
    end

    def reset_config!
      @config = Configuration.new
    end
  end
end

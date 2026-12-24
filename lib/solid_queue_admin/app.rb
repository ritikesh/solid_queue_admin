# frozen_string_literal: true

require "json"
require "rack"
require "solid_queue_admin"
require "solid_queue_admin/web/template"
require "solid_queue_admin/web/csrf"
require "solid_queue_admin/web/assets"
require "solid_queue_admin/web/view"

module SolidQueueAdmin
  # The mountable Rack app: JSON under /api, the dashboard everywhere else.
  #
  #   # config/routes.rb
  #   mount SolidQueueAdmin::App, at: "/jobs"
  #
  #   # config.ru
  #   map("/jobs") { run SolidQueueAdmin::App }
  class App
    ROUTES = [
      [ "GET", %r{\A/\z}, :overview ],
      [ "GET", %r{\A/counts\z}, :counts ],
      [ "GET", %r{\A/csrf\z}, :csrf ],
      [ "GET", %r{\A/errors\z}, :errors ],
      [ "GET", %r{\A/jobs/(?<id>\d+)\z}, :job ],
      [ "GET", %r{\A/jobs/(?<status>[a-z_]+)\z}, :jobs ],
      [ "POST", %r{\A/jobs/(?<id>\d+)/retry\z}, :retry_job ],
      [ "POST", %r{\A/jobs/(?<id>\d+)/discard\z}, :discard_job ],
      [ "POST", %r{\A/jobs/retry\z}, :retry_jobs ],
      [ "POST", %r{\A/jobs/discard\z}, :discard_jobs ],
      [ "POST", %r{\A/finished/clear\z}, :clear_finished ],
      [ "GET", %r{\A/queues\z}, :queues ],
      [ "POST", %r{\A/queues/(?<name>[^/]+)/pause\z}, :pause_queue ],
      [ "POST", %r{\A/queues/(?<name>[^/]+)/resume\z}, :resume_queue ],
      [ "GET", %r{\A/processes\z}, :processes ],
      [ "GET", %r{\A/recurring_tasks\z}, :recurring_tasks ],
      [ "POST", %r{\A/recurring_tasks/(?<key>[^/]+)/run\z}, :run_recurring_task ],
      [ "GET", %r{\A/batches\z}, :batches ],
      [ "GET", %r{\A/batches/(?<id>\d+)\z}, :batch ]
    ].freeze

    API_ONLY = %i[ counts csrf ].freeze
    MAX_JSON_BODY = 1_048_576
    SECTION_TITLES = { failed: "Failed jobs", in_progress: "In progress", blocked: "Blocked jobs", scheduled: "Scheduled jobs",
                       ready: "Ready jobs", finished: "Finished jobs" }.freeze

    def self.call(env) = new(env).call

    def initialize(env)
      @env = env
      @request = Rack::Request.new(env)
      @config = SolidQueueAdmin.config
      path = env["PATH_INFO"].to_s
      @path = path.empty? ? "/" : path
      @api = @path == "/api" || @path.start_with?("/api/")
      @route_path = @api ? @path.delete_prefix("/api") : @path
      @route_path = "/" if @route_path.empty?
    end

    def call
      if (asset = @path[%r{\A/assets/([a-z]+\.(?:css|js))\z}, 1]) && reading?
        return Web::Assets.response(asset, @request.GET["v"]) || not_found
      end
      return not_found unless @api || @config.ui?
      return refuse(:forbidden) unless authorized?
      return refuse(:csrf) unless Web::Csrf.verified?(@request, allowed_origins: @config.allowed_origins)

      finish(dispatch)
    rescue Rack::QueryParser::ParameterTypeError, Rack::QueryParser::InvalidParameterError
      [ 400, json_headers, [ JSON.generate(error: "invalid", message: "the request's parameters couldn't be read") ] ]
    rescue NotFound => error
      failure(404, error)
    rescue ReadOnlyError => error
      failure(403, error)
    rescue Error => error
      failure(422, error)
    end

    private
      # --- routing ---

      def dispatch
        method = reading? ? "GET" : @request.request_method
        allowed = []
        ROUTES.each do |verb, pattern, handler|
          next if API_ONLY.include?(handler) && !@api
          next unless (match = pattern.match(@route_path))
          return send(handler, match) if verb == method

          allowed << verb
        end
        return not_found if allowed.empty?

        [ 405, { "content-type" => "text/plain; charset=utf-8", "allow" => allowed.uniq.join(", ") }, [ "Method not allowed\n" ] ]
      end

      def reading? = %w[ GET HEAD ].include?(@request.request_method)

      def authorized?
        hook = @config.authorize
        hook ? !!hook.call(@request) : false
      end

      # --- reads ---

      def overview(_)
        return json({ counts: SolidQueueAdmin.counts }) if @api

        page("overview", title: "Overview", section: :overview,
             queues: SolidQueueAdmin.queues, processes: SolidQueueAdmin.processes,
             error_groups: SolidQueueAdmin.error_groups.first(5))
      end

      def counts(_) = json(SolidQueueAdmin.counts)

      def csrf(_) = json({ token: Web::Csrf.token(@env) })

      def errors(_)
        filter = filter_params(%i[ class_name queue_name error_message enqueued_from enqueued_to ])
        groups = SolidQueueAdmin.error_groups(filter: filter)
        return json({ items: groups }) if @api

        page("errors", title: "Failed jobs", section: :failed, groups: groups, filter: Filter.build(filter), queue_names: queue_names)
      end

      def jobs(match)
        status = Statuses.fetch(match[:status])
        filter = filter_params
        list = SolidQueueAdmin.jobs(status, filter: filter, before: param("before"), after: param("after"), per_page: param("per_page"))
        return json(list) if @api

        page("jobs", title: SECTION_TITLES.fetch(status), section: status, status: status, list: list,
             filter: Filter.build(filter), queue_names: queue_names)
      end

      def job(match)
        detail = SolidQueueAdmin.job(match[:id])
        return json(detail) if @api

        page("job", title: "#{detail.job.class_name} ##{detail.job.id}", section: detail.job.status, detail: detail)
      end

      def queues(_)
        queues = SolidQueueAdmin.queues
        return json({ items: queues }) if @api

        page("queues", title: "Queues", section: :queues, queues: queues)
      end

      def processes(_)
        processes = SolidQueueAdmin.processes
        return json({ items: processes }) if @api

        page("processes", title: "Processes", section: :processes, processes: processes)
      end

      def recurring_tasks(_)
        tasks = SolidQueueAdmin.recurring_tasks
        return json({ items: tasks }) if @api

        page("recurring_tasks", title: "Recurring tasks", section: :recurring_tasks, tasks: tasks)
      end

      def batches(_)
        supported = SolidQueueAdmin.batches_supported?
        status = param("status")
        if @api
          return json(SolidQueueAdmin.batches(status: status, before: param("before"), after: param("after"), per_page: param("per_page")))
        end

        list = supported ? SolidQueueAdmin.batches(status: status, before: param("before"), after: param("after"), per_page: param("per_page")) : nil
        page("batches", title: "Batches", section: :batches, supported: supported, list: list, status: status.presence&.to_sym)
      end

      def batch(match)
        detail = SolidQueueAdmin.batch(match[:id], before: param("before"), after: param("after"), per_page: param("per_page"))
        return json(detail) if @api

        page("batch", title: detail.batch.description.presence || "Batch ##{detail.batch.id}", section: :batches, detail: detail)
      end

      # --- actions ---

      def retry_job(match) = act { SolidQueueAdmin.retry_job(match[:id], actor: @request) }
      def discard_job(match) = act { SolidQueueAdmin.discard_job(match[:id], actor: @request) }

      def retry_jobs(_)
        act { SolidQueueAdmin.retry_jobs(**bulk_target, actor: @request) }
      end

      def discard_jobs(_)
        act { SolidQueueAdmin.discard_jobs(status: param("status") || "failed", **bulk_target, actor: @request) }
      end

      def clear_finished(_)
        act do
          SolidQueueAdmin.clear_finished(finished_before: param("finished_before"), older_than: param("older_than"),
                                         class_name: param("class_name"), actor: @request)
        end
      end

      def pause_queue(match) = act { SolidQueueAdmin.pause_queue(segment(match[:name]), actor: @request) }
      def resume_queue(match) = act { SolidQueueAdmin.resume_queue(segment(match[:name]), actor: @request) }
      def run_recurring_task(match) = act { SolidQueueAdmin.run_recurring_task(segment(match[:key]), actor: @request) }

      def act
        result = yield
        return json(result) if @api

        redirect_back(flash: result.action, count: result.count, more: result.remaining? ? 1 : nil)
      rescue Error => error
        raise if @api

        redirect_back(alert: error.code)
      end

      # `ids` (a list) or `all` with the filter fields.
      def bulk_target
        ids = params["ids"]
        ids = ids.split(",") if ids.is_a?(String)
        if ids.is_a?(Array) && ids.any?
          { ids: ids.map(&:to_s) }
        elsif %w[ 1 true ].include?(params["all"].to_s)
          { filter: filter_params }
        else
          raise InvalidRequest.new("choose jobs (ids) or all matching (all=1)", code: :no_selection)
        end
      end

      # --- params ---

      def params
        @params ||= begin
          values = @request.params
          values = values.merge(json_body) if !reading? && @request.media_type == "application/json"
          values
        end
      end

      def json_body
        body = @request.body&.read(MAX_JSON_BODY + 1).to_s
        @request.body.rewind if @request.body.respond_to?(:rewind)
        raise InvalidRequest.new("the JSON body is too large", code: :invalid) if body.bytesize > MAX_JSON_BODY
        return {} if body.strip.empty?

        parsed = JSON.parse(body)
        parsed.is_a?(Hash) ? parsed.transform_values { |value| value.is_a?(Integer) ? value.to_s : value } : {}
      rescue JSON::ParserError
        raise InvalidRequest.new("the body isn't valid JSON", code: :invalid)
      end

      def param(name)
        value = params[name]
        value = value.to_s if value.is_a?(Integer)
        value.is_a?(String) && !value.empty? ? value : nil
      end

      def filter_params(names = Filter.members)
        source = params["filter"].is_a?(Hash) ? params["filter"] : params
        names.to_h { |name| [ name, source[name.to_s].is_a?(String) || source[name.to_s].is_a?(Integer) ? source[name.to_s].to_s : nil ] }.compact
      end

      def segment(value) = Rack::Utils.unescape_path(value.to_s)

      def queue_names = SolidQueue::Pause.distinct.pluck(:queue_name) | SolidQueue::Queue.all.map(&:name)

      # --- responses ---

      def page(template, title:, section:, http_status: 200, **locals)
        context = Web::Context.new(request: @request, config: @config, csrf_token: Web::Csrf.token(@env), counts: SolidQueueAdmin.counts)
        content = Web::View.new(context, locals.merge(section: section)).render_template(template)
        body = Web::View.new(context, title: title, section: section, content: content).render_template("layout")
        [ http_status, html_headers, [ body.to_str ] ]
      end

      def json(value, status: 200)
        [ status, json_headers, [ JSON.generate(Serializable.dump(value)) ] ]
      end

      def redirect_back(**flash)
        target = safe_return_path(params["return_to"]) || "/"
        path, query = target.split("?", 2)
        values = URI.decode_www_form(query.to_s).to_h.except("flash", "alert", "count", "more")
        values.merge!(flash.compact.transform_keys(&:to_s).transform_values(&:to_s))
        location = "#{@request.script_name}#{path}#{"?#{URI.encode_www_form(values)}" unless values.empty?}"
        [ 303, html_headers.merge("location" => location), [] ]
      end

      # Only paths inside the app: "/jobs/failed?queue_name=x", never "//evil.example" or a full URL.
      def safe_return_path(value)
        value.is_a?(String) && value.match?(%r{\A/(?![/\\])[^\s\\]*\z}) ? value : nil
      end

      def failure(status, error)
        return json({ error: error.code, message: error.message }, status: status) if @api || !reading?

        page("error", title: status == 404 ? "Not found" : "Something went wrong", section: nil, http_status: status,
             code: status, message: error.message)
      end

      def not_found
        return json({ error: :not_found, message: "not found" }, status: 404) if @api

        [ 404, html_headers.merge("content-type" => "text/plain; charset=utf-8"), [ "Not found\n" ] ]
      end

      def refuse(reason)
        # An authorize that asks for credentials (basic_auth) answers 401 with its challenge.
        challenge = reason == :forbidden && @config.authorize.respond_to?(:challenge) ? @config.authorize.challenge : nil
        status = challenge ? 401 : 403
        message = if reason == :csrf
          "This request came from another site or without a valid token, so it was refused."
        elsif @config.authorize.nil?
          "Access isn't configured. Set SolidQueueAdmin.config.authorize to decide who may use this dashboard."
        elsif challenge
          "Sign in to use this dashboard."
        else
          "You don't have access to this dashboard."
        end

        response = if @api || !wants_html?
          json({ error: challenge ? :unauthorized : reason, message: message }, status: status)
        else
          context = Web::Context.new(request: @request, config: @config, csrf_token: nil, counts: nil)
          body = Web::View.new(context, message: message).render_template("forbidden")
          [ status, html_headers, [ body.to_str ] ]
        end
        response[1] = response[1].merge(challenge) if challenge
        response
      end

      def wants_html? = @request.get_header("HTTP_ACCEPT").to_s.then { |accept| accept.empty? || accept.include?("html") || accept.include?("*/*") }

      def finish(response)
        response[2] = [] if @request.request_method == "HEAD"
        response
      end

      def html_headers
        {
          "content-type" => "text/html; charset=utf-8",
          "cache-control" => "no-store",
          "content-security-policy" => content_security_policy,
          "x-content-type-options" => "nosniff",
          "referrer-policy" => "same-origin"
        }.merge(frame_options)
      end

      def json_headers
        {
          "content-type" => "application/json; charset=utf-8",
          "cache-control" => "no-store",
          "content-security-policy" => "default-src 'none'; frame-ancestors 'none'",
          "x-content-type-options" => "nosniff",
          "referrer-policy" => "same-origin"
        }
      end

      def content_security_policy
        "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; " \
          "form-action 'self'; base-uri 'none'; frame-ancestors #{@config.frame_ancestors}"
      end

      def frame_options
        case @config.frame_ancestors.to_s.strip
        when "'none'" then { "x-frame-options" => "DENY" }
        when "'self'" then { "x-frame-options" => "SAMEORIGIN" }
        else {}
        end
      end
  end
end

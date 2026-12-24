# frozen_string_literal: true

require "json"
require "uri"

module SolidQueueAdmin
  module Web
    # What every page knows: the request, the mount path, the CSRF token and the sidebar's counts.
    Context = Struct.new(:request, :config, :csrf_token, :counts, keyword_init: true) do
      def script_name = request.script_name.to_s
      def params = request.GET
    end

    # The object templates run in. Each render gets a fresh View whose instance variables are the
    # render's locals.
    class View
      STATUS_LABELS = {
        failed: "Failed", in_progress: "In progress", blocked: "Blocked", scheduled: "Scheduled",
        ready: "Ready", finished: "Finished", pending: "Pending", enqueued: "Enqueued", completed: "Completed"
      }.freeze

      FLASH = {
        "retry" => "Retried %{count}.",
        "discard" => "Discarded %{count}.",
        "pause" => "Paused the queue. Workers stop picking up its jobs.",
        "resume" => "Resumed the queue.",
        "run_now" => "Enqueued the task's job.",
        "clear" => "Cleared %{count} finished."
      }.freeze

      ALERTS = {
        "not_found" => "That job is gone: it may have finished, been retried or been discarded.",
        "read_only" => "This dashboard is read-only.",
        "not_failed" => "That job hasn't failed, so there is nothing to retry.",
        "in_progress" => "Jobs in progress can't be discarded.",
        "finished" => "Finished jobs are cleared, not discarded.",
        "not_enqueued" => "The task's job could not be enqueued. Check the job class exists.",
        "unsupported" => "This Solid Queue version doesn't support that.",
        "no_selection" => "Choose at least one job first.",
        "invalid" => "That request wasn't valid. Check the filters and try again."
      }.freeze

      # Lucide's icons (https://lucide.dev), as published in lucide-static 1.96.0, under its ISC license
      # and, for those derived from Feather, Feather's MIT license: both in LICENSE-lucide.txt. Each is
      # named by its Lucide name, drawn on a 24x24 grid with the stroke set on the <svg> (#icon).
      ICONS = {
        "alert" => '<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3" /><path d="M12 9v4" /><path d="M12 17h.01" />', # triangle-alert
        "activity" => '<path d="M22 12h-2.48a2 2 0 0 0-1.93 1.46l-2.35 8.36a.25.25 0 0 1-.48 0L9.24 2.18a.25.25 0 0 0-.48 0l-2.35 8.36A2 2 0 0 1 4.49 12H2" />', # activity
        "lock" => '<rect width="18" height="11" x="3" y="11" rx="2" ry="2" /><path d="M7 11V7a5 5 0 0 1 10 0v4" />', # lock
        "clock" => '<circle cx="12" cy="12" r="10" /><path d="M12 6v6l4 2" />', # clock
        "inbox" => '<polyline points="22 12 16 12 14 15 10 15 8 12 2 12" /><path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11" />', # inbox
        "check" => '<circle cx="12" cy="12" r="10" /><path d="m16 9-5.5 5.5L8 12" />', # circle-check
        "layers" => '<path d="M12.83 2.18a2 2 0 0 0-1.66 0L2.6 6.08a1 1 0 0 0 0 1.83l8.58 3.91a2 2 0 0 0 1.66 0l8.58-3.9a1 1 0 0 0 0-1.83z" /><path d="M2 12a1 1 0 0 0 .58.91l8.6 3.91a2 2 0 0 0 1.65 0l8.58-3.9A1 1 0 0 0 22 12" /><path d="M2 17a1 1 0 0 0 .58.91l8.6 3.91a2 2 0 0 0 1.65 0l8.58-3.9A1 1 0 0 0 22 17" />', # layers
        "server" => '<rect width="20" height="8" x="2" y="2" rx="2" ry="2" /><rect width="20" height="8" x="2" y="14" rx="2" ry="2" /><line x1="6" x2="6.01" y1="6" y2="6" /><line x1="6" x2="6.01" y1="18" y2="18" />', # server
        "repeat" => '<path d="m17 2 4 4-4 4" /><path d="M3 11v-1a4 4 0 0 1 4-4h14" /><path d="m7 22-4-4 4-4" /><path d="M21 13v1a4 4 0 0 1-4 4H3" />', # repeat
        "package" => '<path d="M11 21.73a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73z" /><path d="M12 22V12" /><polyline points="3.29 7 12 12 20.71 7" /><path d="m7.5 4.27 9 5.15" />', # package
        "home" => '<path d="M15 21v-8a1 1 0 0 0-1-1h-4a1 1 0 0 0-1 1v8" /><path d="M3 10a2 2 0 0 1 .709-1.528l7-6a2 2 0 0 1 2.582 0l7 6A2 2 0 0 1 21 10v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z" />', # house
        "copy" => '<rect width="14" height="14" x="8" y="8" rx="2" ry="2" /><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2" />', # copy
        "refresh" => '<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8" /><path d="M21 3v5h-5" /><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16" /><path d="M8 16H3v5" />', # refresh-cw
        "x" => '<path d="M18 6 6 18" /><path d="m6 6 12 12" />', # x
        "chevron-left" => '<path d="m15 18-6-6 6-6" />', # chevron-left
        "chevron-right" => '<path d="m9 18 6-6-6-6" />', # chevron-right
        "play" => '<path d="M5 5a2 2 0 0 1 3.008-1.728l11.997 6.998a2 2 0 0 1 .003 3.458l-12 7A2 2 0 0 1 5 19z" />', # play
        "pause" => '<rect x="14" y="3" width="5" height="18" rx="1" /><rect x="5" y="3" width="5" height="18" rx="1" />', # pause
        "trash" => '<path d="M10 11v6" /><path d="M14 11v6" /><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6" /><path d="M3 6h18" /><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2" />', # trash-2
        "rotate" => '<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8" /><path d="M3 3v5h5" />', # rotate-ccw
        "filter" => '<path d="M10 20a1 1 0 0 0 .553.895l2 1A1 1 0 0 0 14 21v-7a2 2 0 0 1 .517-1.341L21.74 4.67A1 1 0 0 0 21 3H3a1 1 0 0 0-.742 1.67l7.225 7.989A2 2 0 0 1 10 14z" />', # funnel
        "logo" => '<path d="M21 8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16Z" /><path d="m3.3 7 8.7 5 8.7-5" /><path d="M12 22V12" />' # box
      }.freeze

      # Compiles every template up front, so requests never define methods.
      def self.compile_all
        Dir[File.join(Template::DIR, "*.erb")].each { |path| Template.define(self, File.basename(path, ".erb")) }
      end

      def self.template(name)
        method = Template.method_name(name)
        Template.define(self, name) if SolidQueueAdmin::Web.reload_templates? || !method_defined?(method)
        method
      end

      def initialize(context, locals = {})
        @context = context
        locals.each { |key, value| instance_variable_set(:"@#{key}", value) }
      end

      def render_template(name)
        SafeString.new(public_send(self.class.template(name)))
      end

      # A partial, rendered with its own locals.
      def render(name, **locals)
        View.new(@context, locals).render_template(name)
      end

      # --- escaping ---

      def __escape(value)
        case value
        when SafeString then value
        when nil then ""
        else ERB::Util.html_escape(value.to_s)
        end
      end

      def h(value) = SafeString.new(__escape(value))
      def raw(value) = SafeString.new(value.to_s)

      def tag(name, content = nil, **attributes)
        attrs = attributes.filter_map do |key, value|
          next if value.nil? || value == false

          attr = key.to_s.tr("_", "-")
          value == true ? " #{attr}" : %( #{attr}="#{__escape(value)}")
        end.join
        raw("<#{name}#{attrs}>#{__escape(content)}</#{name}>")
      end

      # --- context ---

      def config = @context.config
      def counts = @context.counts
      def csrf_token = @context.csrf_token
      def request = @context.request
      def query = @context.params
      def read_only? = config.read_only?

      # --- urls ---

      def url(path, params = {})
        query = params.to_h.reject { |_, value| value.nil? || value == "" }
        base = "#{@context.script_name}#{path}"
        query.empty? ? base : "#{base}?#{URI.encode_www_form(query)}"
      end

      def asset_url(name) = url("/assets/#{name}", v: Assets.digest(name))

      # The current page's path relative to the mount, with its query: where an action comes back to.
      def current_path(overrides = {})
        params = query.except("flash", "alert", "count", "more").merge(overrides.transform_keys(&:to_s))
        params = params.reject { |_, value| value.nil? || value == "" }
        path = request.path_info.to_s.empty? ? "/" : request.path_info
        params.empty? ? path : "#{path}?#{URI.encode_www_form(params)}"
      end

      def nav_link(label, path, icon:, active:, count: nil, tone: nil)
        badge = count.nil? ? "" : %(<span class="nav-count#{" nav-count-#{tone}" if tone && count.positive?}">#{number(count)}</span>)
        raw(%(<a class="nav-link" href="#{__escape(url(path))}"#{' aria-current="page"' if active}>#{icon(icon)}<span class="nav-label">#{__escape(label)}</span>#{badge}</a>))
      end

      # --- forms ---

      def csrf_field
        csrf_token ? raw(%(<input type="hidden" name="#{Csrf::PARAM}" value="#{__escape(csrf_token)}">)) : raw("")
      end

      def return_field(path = current_path)
        raw(%(<input type="hidden" name="return_to" value="#{__escape(path)}">))
      end

      def hidden_fields(params)
        raw(params.map { |key, value| %(<input type="hidden" name="#{__escape(key)}" value="#{__escape(value)}">) }.join)
      end

      # --- formatting ---

      def icon(name, label: nil)
        aria = label ? %( role="img" aria-label="#{__escape(label)}") : ' aria-hidden="true"'
        raw(%(<svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"#{aria}>#{ICONS.fetch(name)}</svg>))
      end

      def schedule_zone
        zone = SolidQueue.respond_to?(:time_zone) ? SolidQueue.time_zone : nil
        zone.respond_to?(:name) ? zone.name : (zone || "UTC").to_s
      end

      def section_title(status) = SolidQueueAdmin::App::SECTION_TITLES.fetch(status)
      def discardable?(status) = SolidQueueAdmin::Statuses::DISCARDABLE.include?(status)

      def status_label(status) = STATUS_LABELS.fetch(status.to_sym, status.to_s.tr("_", " ").capitalize)

      def status_badge(status)
        return raw(%(<span class="badge">Unknown</span>)) if status.nil?

        raw(%(<span class="badge badge-#{__escape(status.to_s.tr('_', '-'))}"><span class="dot" aria-hidden="true"></span>#{__escape(status_label(status))}</span>))
      end

      def number(value) = value.to_i.to_s.reverse.scan(/\d{1,3}/).join(",").reverse.then { |s| value.to_i.negative? ? "-#{s}" : s }

      def pluralize(count, singular, plural = "#{singular}s")
        "#{number(count)} #{count == 1 ? singular : plural}"
      end

      def truncate(text, length)
        text = text.to_s
        text.length > length ? "#{text[0, length - 1]}…" : text
      end

      def time_tag(time, missing: "—")
        return raw(%(<span class="muted">#{__escape(missing)}</span>)) if time.nil?

        time = time.to_time.utc
        exact = time.strftime("%Y-%m-%d %H:%M:%S UTC")
        raw(%(<time datetime="#{time.iso8601(3)}" title="#{exact}" data-relative>#{__escape(relative_time(time))}</time>))
      end

      def exact_time(time)
        return raw(%(<span class="muted">—</span>)) if time.nil?

        time = time.to_time.utc
        raw(%(<time datetime="#{time.iso8601(3)}" data-exact>#{time.strftime("%Y-%m-%d %H:%M:%S UTC")}</time>))
      end

      def relative_time(time, now = Time.now)
        seconds = (now - time).round
        phrase = duration(seconds.abs, short: false, parts: 1)
        return "just now" if seconds.abs < 5

        seconds.positive? ? "#{phrase} ago" : "in #{phrase}"
      end

      UNITS = [ [ "d", "day", 86_400 ], [ "h", "hour", 3_600 ], [ "m", "minute", 60 ], [ "s", "second", 1 ] ].freeze

      def duration(seconds, short: true, parts: 2)
        seconds = seconds.to_i
        return short ? "0s" : "0 seconds" if seconds <= 0

        UNITS.each_with_object([]) do |(abbr, word, size), out|
          next if out.size >= parts || seconds < size

          amount, seconds = seconds.divmod(size)
          out << (short ? "#{amount}#{abbr}" : "#{amount} #{word}#{'s' unless amount == 1}")
        end.join(" ")
      end

      def json(value) = JSON.pretty_generate(Serializable.dump(value))

      def compact_json(value) = JSON.generate(Serializable.dump(value))

      def arguments_preview(arguments, length = 90)
        text = Array(readable_arguments(arguments)).map { |argument| compact_json(argument) }.join(", ")
        truncate(text, length)
      end

      ACTIVE_JOB_MARKERS = %w[ _aj_symbol_keys _aj_ruby2_keywords ].freeze

      # Active Job's serialized arguments without its bookkeeping keys, and records as their GlobalID.
      def readable_arguments(value)
        case value
        when Array then value.map { |item| readable_arguments(item) }
        when Hash
          return value["_aj_globalid"] if value.keys == [ "_aj_globalid" ]

          value.except(*ACTIVE_JOB_MARKERS).transform_values { |item| readable_arguments(item) }
        else value
        end
      end

      # Backtrace lines from gems and Ruby itself, shown dimmed.
      def framework_frame?(line) = line.to_s.match?(%r{/gems/|/ruby/\d|<internal:|/rubygems/|bundler/})

      def copy_button(target_id, label: "Copy")
        raw(%(<button type="button" class="btn btn-ghost btn-icon copy" data-copy="#{__escape(target_id)}" title="#{__escape(label)}" hidden>#{icon('copy')}<span class="sr-only">#{__escape(label)}</span></button>))
      end

      # A success or problem message after an action, from fixed texts chosen by code.
      def flash
        if (alert = ALERTS[query["alert"].to_s])
          { tone: "danger", text: alert }
        elsif (template = FLASH[query["flash"].to_s])
          count = Integer(query["count"].to_s, exception: false) || 0
          text = format(template, count: pluralize(count, "job"))
          text += " More jobs matched than one action handles; run it again to continue." if query["more"] == "1"
          { tone: "success", text: text }
        end
      end

      def empty_state(title, text = nil, icon: "inbox", action: nil)
        render("_empty", title: title, text: text, icon_name: icon, action: action)
      end
    end
  end
end

SolidQueueAdmin::Web::View.compile_all

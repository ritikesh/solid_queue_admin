# frozen_string_literal: true

require "securerandom"
require "rack/utils"

module SolidQueueAdmin
  module Web
    # Cross-site request forgery protection for every unsafe request (anything but GET, HEAD, OPTIONS):
    #
    # 1. Fetch metadata: a browser's Sec-Fetch-Site must be same-origin (or none, a user-initiated
    #    request); cross-site and same-site requests are refused.
    # 2. Origin: when the browser sends an Origin, it must be the request's own origin or one of
    #    config.allowed_origins.
    # 3. Token: when the request carries cookies and a session is available in env["rack.session"],
    #    the session's token must come back in the `_csrf` parameter or the X-CSRF-Token header. The
    #    dashboard's forms include it; JSON clients read it from GET /api/csrf.
    #
    # A request without cookies can't ride on a browser's session, so it needs no token: API clients
    # that authenticate with a header (checked in config.authorize) post without one.
    module Csrf
      SESSION_KEY = "solid_queue_admin.csrf_token"
      PARAM = "_csrf"
      HEADER = "HTTP_X_CSRF_TOKEN"
      SAFE_METHODS = %w[ GET HEAD OPTIONS ].freeze

      module_function

      # The session's token, created on first use; nil when there is no session.
      def token(env)
        session = env["rack.session"]
        return nil unless session

        session[SESSION_KEY] ||= SecureRandom.urlsafe_base64(32)
      end

      def verified?(request, allowed_origins: [])
        return true if SAFE_METHODS.include?(request.request_method)

        same_origin?(request, allowed_origins) && token_valid?(request)
      end

      def same_origin?(request, allowed_origins)
        site = request.get_header("HTTP_SEC_FETCH_SITE")
        return false if site && !%w[ same-origin none ].include?(site)

        origin = request.get_header("HTTP_ORIGIN")
        return true if origin.nil? || origin.empty?

        origin == request.base_url || Array(allowed_origins).include?(origin)
      end

      def token_valid?(request)
        session = request.env["rack.session"]
        return true unless session && request.get_header("HTTP_COOKIE").to_s != ""

        expected = session[SESSION_KEY]
        given = request.get_header(HEADER) || request.params[PARAM]
        expected.is_a?(String) && given.is_a?(String) && Rack::Utils.secure_compare(expected, given)
      end
    end
  end
end

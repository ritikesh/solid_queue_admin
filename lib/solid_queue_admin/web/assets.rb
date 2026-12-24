# frozen_string_literal: true

require "digest"

module SolidQueueAdmin
  module Web
    # The dashboard's own stylesheet and script, served by the app itself: no asset pipeline, no CDN.
    module Assets
      DIR = File.expand_path("assets", __dir__)
      TYPES = { "app.css" => "text/css; charset=utf-8", "app.js" => "text/javascript; charset=utf-8" }.freeze

      module_function

      def response(name, version)
        return nil unless TYPES.key?(name)

        body = read(name)
        cache = version == digest(name) ? "public, max-age=31536000, immutable" : "no-cache"
        headers = {
          "content-type" => TYPES.fetch(name),
          "cache-control" => cache,
          "etag" => %("#{digest(name)}"),
          "x-content-type-options" => "nosniff"
        }
        [ 200, headers, [ body ] ]
      end

      def read(name)
        return File.read(File.join(DIR, name)) if Web.reload_templates?

        (@bodies ||= {})[name] ||= File.read(File.join(DIR, name)).freeze
      end

      def digest(name)
        return Digest::SHA256.hexdigest(read(name))[0, 16] if Web.reload_templates?

        (@digests ||= {})[name] ||= Digest::SHA256.hexdigest(read(name))[0, 16]
      end
    end

    # Set SOLID_QUEUE_ADMIN_RELOAD=1 while working on the dashboard to re-read templates and assets on
    # every request.
    def self.reload_templates? = ENV["SOLID_QUEUE_ADMIN_RELOAD"] == "1"
  end
end

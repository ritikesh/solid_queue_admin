# frozen_string_literal: true

require "digest"
require "rack/auth/basic"
require "rack/utils"

module SolidQueueAdmin
  # An `authorize` for apps with no sign-in of their own: one username and password, asked for by the
  # browser. Both are compared as SHA-256 digests in constant time, so neither their contents nor
  # their lengths leak through timing. A refused request is answered 401 with a challenge, so the
  # browser asks for them (App#refuse).
  class BasicAuth
    def initialize(username, password, realm: "Solid Queue")
      raise ArgumentError, "basic_auth needs a username and a password" if username.to_s.empty? || password.to_s.empty?

      @username = digest(username)
      @password = digest(password)
      @realm = realm.to_s.delete('"\\')
    end

    def call(request)
      auth = Rack::Auth::Basic::Request.new(request.env)
      return false unless auth.provided? && auth.basic?

      username, password = auth.credentials
      # Both compared, always, so a wrong username takes as long as a wrong password.
      matches = Rack::Utils.secure_compare(digest(username), @username)
      Rack::Utils.secure_compare(digest(password), @password) & matches
    end

    # The headers a refused request is answered with, asking for the username and password.
    def challenge = { "www-authenticate" => %(Basic realm="#{@realm}", charset="UTF-8") }

    private
      def digest(value) = Digest::SHA256.digest(value.to_s)
  end
end

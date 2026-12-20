# frozen_string_literal: true

module AppleSignIn
  # Apple returns to the callback with a cross-site POST (response_mode
  # form_post). Browsers don't send our SameSite=Lax session cookie with it,
  # so OmniAuth would lose the state and nonce it stored and reject the
  # sign-in. This middleware, placed before OmniAuth, answers that POST with
  # a 303 to the same URL as a GET, a top-level navigation that does carry
  # the cookie, and OmniAuth handles the callback there.
  class FormPostBridge
    FIELDS = %w[code state user error].freeze

    def initialize(app, path: "/auth/apple/callback")
      @app = app
      @path = path
    end

    def call(env)
      request = Rack::Request.new(env)
      return @app.call(env) unless request.post? && request.path == @path

      query = Rack::Utils.build_query(request.POST.slice(*FIELDS))
      [ 303, { "location" => "#{@path}?#{query}", "cache-control" => "no-store" }, [] ]
    end
  end
end

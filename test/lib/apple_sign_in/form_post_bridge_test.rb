require "test_helper"

class AppleSignIn::FormPostBridgeTest < ActiveSupport::TestCase
  setup do
    @downstream = ->(_env) { [ 200, {}, [ "downstream" ] ] }
    @bridge = AppleSignIn::FormPostBridge.new(@downstream)
  end

  test "Apple's form POST becomes a GET to the same callback, keeping only its fields" do
    env = Rack::MockRequest.env_for("/auth/apple/callback", method: "POST",
      params: { code: "c1", state: "s1", user: '{"name":{"firstName":"Umyt"}}', id_token: "jwt", extra: "x" })

    status, headers, = @bridge.call(env)

    assert_equal 303, status
    location = URI(headers["location"])
    assert_equal "/auth/apple/callback", location.path
    assert_equal({ "code" => "c1", "state" => "s1", "user" => '{"name":{"firstName":"Umyt"}}' }, Rack::Utils.parse_query(location.query))
    assert_equal "no-store", headers["cache-control"]
  end

  test "the 303 leaves the browser's session cookie alone, even when something writes the session" do
    # Stands in for the CSP nonce, which a middleware between the session and
    # the bridge writes into the session on the way out.
    session_writer = ->(app) { ->(env) { app.call(env).tap { env["rack.session"][:csp_nonce] = "n1" } } }
    stack = Rack::Session::Cookie.new(session_writer.call(@bridge), secret: "s" * 64)

    response = Rack::MockRequest.new(stack).post("/auth/apple/callback", params: { code: "c1", state: "s1" })

    assert_equal 303, response.status
    assert_nil response.headers["set-cookie"]
  end

  test "an error from Apple is passed on" do
    env = Rack::MockRequest.env_for("/auth/apple/callback", method: "POST", params: { error: "user_cancelled_authorize", state: "s1" })

    _, headers, = @bridge.call(env)

    assert_equal({ "error" => "user_cancelled_authorize", "state" => "s1" }, Rack::Utils.parse_query(URI(headers["location"]).query))
  end

  test "other requests go through untouched" do
    [ [ "/auth/apple/callback", "GET" ], [ "/auth/google_oauth2/callback", "POST" ] ].each do |path, method|
      status, _, body = @bridge.call(Rack::MockRequest.env_for(path, method: method))
      assert_equal [ 200, [ "downstream" ] ], [ status, body ]
    end
  end
end

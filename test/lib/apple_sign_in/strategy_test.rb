require "test_helper"

# The strategy and bridge are loaded by config/initializers/omniauth_apple.rb.
class AppleSignIn::StrategyTest < ActiveSupport::TestCase
  SERVICES_ID = "dev.umyt.atlantis.web"

  setup do
    # The suite mocks every OmniAuth strategy; these tests run the real one.
    @test_mode = OmniAuth.config.test_mode
    OmniAuth.config.test_mode = false
    @team_key = OpenSSL::PKey::EC.generate("prime256v1")
    @apple_key = OpenSSL::PKey::RSA.generate(2048)
    @apple_jwk = JWT::JWK.new(@apple_key, kid: "apple-kid")
    AppleSignIn.stubs(:apple_keys).returns({ "keys" => [ @apple_jwk.export ] })
  end

  teardown do
    OmniAuth.config.test_mode = @test_mode
  end

  test "the client secret is an ES256 JWT for this team, key and services ID" do
    now = Time.utc(2026, 12, 20, 12)
    secret = AppleSignIn.client_secret(team_id: "TEAM123", key_id: "KEY123", client_id: SERVICES_ID,
      private_key: @team_key.to_pem, now: now)

    claims, header = JWT.decode(secret, @team_key, true, algorithms: [ "ES256" ], verify_expiration: false)
    assert_equal({ "alg" => "ES256", "kid" => "KEY123" }, header.slice("alg", "kid"))
    assert_equal "TEAM123", claims["iss"]
    assert_equal SERVICES_ID, claims["sub"]
    assert_equal "https://appleid.apple.com", claims["aud"]
    assert_equal 300, claims["exp"] - claims["iat"]
  end

  test "an ID token signed by Apple for this services ID is accepted" do
    claims = AppleSignIn.verify_id_token(id_token(sub: "001.abc"), client_id: SERVICES_ID)

    assert_equal "001.abc", claims["sub"]
  end

  test "an ID token for another app, from another issuer, expired or unsigned is refused" do
    [
      id_token(aud: "com.example.other"),
      id_token(iss: "https://accounts.example.com"),
      id_token(exp: 1.minute.ago.to_i),
      id_token(key: OpenSSL::PKey::RSA.generate(2048))
    ].each do |token|
      assert_raises(JWT::DecodeError) { AppleSignIn.verify_id_token(token, client_id: SERVICES_ID) }
    end
    assert_raises(JWT::DecodeError) { AppleSignIn.verify_id_token(nil, client_id: SERVICES_ID) }
  end

  test "the callback signs in with the ID token's subject and the first sign-in's name" do
    env = callback_env(nonce: "n-1", user: { name: { firstName: "Umyt", lastName: "N" }, email: "u@example.com" })
    stub_token_exchange(id_token(sub: "001.abc", email: "u@example.com", nonce: "n-1"))

    strategy.call(env)

    auth = env["omniauth.auth"]
    assert_equal "apple", auth.provider
    assert_equal "001.abc", auth.uid
    assert_equal "u@example.com", auth.info.email
    assert_equal "Umyt", auth.info.first_name
    assert_equal "Umyt N", auth.info.name
    assert_nil env["rack.session"]["omniauth.apple.nonce"], "the nonce is single-use"
  end

  test "a later sign-in without the name still signs in" do
    env = callback_env(nonce: "n-2")
    stub_token_exchange(id_token(sub: "001.abc", email: "u@example.com", nonce: "n-2"))

    strategy.call(env)

    assert_equal "001.abc", env["omniauth.auth"].uid
    assert_nil env["omniauth.auth"].info.first_name
  end

  test "an ID token with another nonce is refused" do
    env = callback_env(nonce: "expected")
    stub_token_exchange(id_token(nonce: "replayed"))

    status, headers, = strategy.call(env)

    assert_nil env["omniauth.auth"]
    assert_equal 302, status
    assert_match %r{/auth/failure}, headers["Location"]
  end

  test "the authorization request asks for the name and email by form_post with a nonce" do
    strategy_instance = AppleSignIn::Strategy.new(->(_env) { [ 200, {}, [] ] }, SERVICES_ID, nil)
    strategy_instance.instance_variable_set(:@env, Rack::MockRequest.env_for("/auth/apple", "rack.session" => {}))

    params = strategy_instance.authorize_params

    assert_equal "form_post", params[:response_mode]
    assert_equal "name email", params[:scope]
    assert params[:nonce].present?
    assert_equal params[:nonce], strategy_instance.env["rack.session"]["omniauth.apple.nonce"]
  end

  private
    def strategy
      AppleSignIn::Strategy.new(->(_env) { [ 200, {}, [ "ok" ] ] }, SERVICES_ID, nil,
        team_id: "TEAM123", key_id: "KEY123", private_key: @team_key.to_pem)
    end

    def callback_env(nonce:, user: nil)
      query = { code: "auth-code", state: "state-1" }
      query[:user] = user.to_json if user
      Rack::MockRequest.env_for("https://money.umyt.dev/auth/apple/callback?#{query.to_query}",
        "rack.session" => { "omniauth.state" => "state-1", "omniauth.apple.nonce" => nonce })
    end

    def stub_token_exchange(token)
      access_token = OAuth2::AccessToken.from_hash(OAuth2::Client.new(SERVICES_ID, "secret"),
        "access_token" => "at", "expires_in" => 3600, "id_token" => token)
      AppleSignIn::Strategy.any_instance.stubs(:build_access_token).returns(access_token)
    end

    def id_token(sub: "001.abc", email: "u@example.com", nonce: "n", aud: SERVICES_ID,
                 iss: "https://appleid.apple.com", exp: 10.minutes.from_now.to_i, key: @apple_key)
      payload = { iss: iss, aud: aud, sub: sub, email: email, email_verified: "true", nonce: nonce,
                  iat: Time.now.to_i, exp: exp }
      JWT.encode(payload, key, "RS256", { kid: "apple-kid" })
    end
end

# frozen_string_literal: true

require "omniauth-oauth2"

module AppleSignIn
  # Sign in with Apple as an OmniAuth strategy. Apple is close to OpenID
  # Connect but differs in ways the generic strategy can't handle: it has no
  # userinfo endpoint (everything is in the ID token), its client secret is a
  # short-lived ES256 JWT signed with the team's key, and it sends the name
  # only once, as a "user" form field on the first sign-in.
  class Strategy < OmniAuth::Strategies::OAuth2
    ISSUER = "https://appleid.apple.com"
    KEYS_URL = "#{ISSUER}/auth/keys"
    NONCE_KEY = "omniauth.apple.nonce"

    option :name, "apple"
    option :team_id
    option :key_id
    option :private_key
    option :client_options,
      site: ISSUER,
      authorize_url: "/auth/authorize",
      token_url: "/auth/token",
      auth_scheme: :request_body
    # Apple only returns the name and email with form_post (see FormPostBridge).
    option :authorize_params, response_mode: "form_post", scope: "name email"

    uid { id_token_claims["sub"] }

    info do
      {
        email: id_token_claims["email"],
        email_verified: ActiveModel::Type::Boolean.new.cast(id_token_claims["email_verified"]),
        name: [ first_name, last_name ].compact_blank.join(" ").presence,
        first_name: first_name,
        last_name: last_name
      }.compact
    end

    extra do
      { raw_info: id_token_claims.merge("user" => user_payload) }
    end

    def authorize_params
      super.merge(nonce: session[NONCE_KEY] = SecureRandom.urlsafe_base64(24))
    end

    # The secret is a fresh JWT on every token exchange, so nothing expires.
    def client
      options.client_secret = AppleSignIn.client_secret(
        team_id: options.team_id, key_id: options.key_id,
        client_id: options.client_id, private_key: options.private_key
      )
      super
    end

    # OmniAuth appends the query string; Apple compares the bare URL.
    def callback_url
      options[:redirect_uri] || (full_host + callback_path)
    end

    private
      def id_token_claims
        @id_token_claims ||= begin
          claims = AppleSignIn.verify_id_token(access_token.params["id_token"], client_id: options.client_id)
          expected_nonce = session.delete(NONCE_KEY)
          unless expected_nonce.present? && ActiveSupport::SecurityUtils.secure_compare(claims["nonce"].to_s, expected_nonce)
            raise CallbackError.new(:nonce_mismatch, "The ID token's nonce doesn't match this sign-in")
          end
          claims
        rescue JWT::DecodeError => e
          raise CallbackError.new(:invalid_id_token, e.message)
        end
      end

      # {"name":{"firstName":..,"lastName":..},"email":..}, first sign-in only.
      def user_payload
        @user_payload ||= begin
          raw = request.params["user"]
          raw.present? ? JSON.parse(raw) : {}
        rescue JSON::ParserError
          {}
        end
      end

      def first_name
        user_payload.dig("name", "firstName").presence
      end

      def last_name
        user_payload.dig("name", "lastName").presence
      end
  end

  class << self
    # The client secret Apple expects: an ES256 JWT from the team's private
    # key, valid for five minutes.
    def client_secret(team_id:, key_id:, client_id:, private_key:, now: Time.now)
      key = OpenSSL::PKey::EC.new(private_key)
      payload = { iss: team_id, iat: now.to_i, exp: now.to_i + 300, aud: Strategy::ISSUER, sub: client_id }
      JWT.encode(payload, key, "ES256", { kid: key_id })
    end

    # Checks the ID token's signature against Apple's published keys, and its
    # issuer, audience and expiry. Returns the claims.
    def verify_id_token(id_token, client_id:)
      raise JWT::DecodeError, "Apple returned no ID token" if id_token.blank?

      claims, = JWT.decode(
        id_token, nil, true,
        algorithms: [ "RS256" ],
        jwks: method(:apple_keys),
        iss: Strategy::ISSUER, verify_iss: true,
        aud: client_id, verify_aud: true
      )
      claims
    end

    private
      # JWKS loader for JWT.decode: cached for an hour, refetched when Apple
      # signs with a key we haven't seen (key rotation).
      def apple_keys(options)
        Rails.cache.delete("apple_sign_in/jwks") if options[:kid_not_found]
        Rails.cache.fetch("apple_sign_in/jwks", expires_in: 1.hour) do
          JSON.parse(Faraday.get(Strategy::KEYS_URL).body)
        end
      end
  end
end

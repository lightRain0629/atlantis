# frozen_string_literal: true

require "test_helper"

class Api::V1::FamilyAiKeysControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @user.api_keys.active.destroy_all
    @api_key = create_api_key(@user, %w[read_write])
    @read_only_api_key = create_api_key(@user, %w[read], source: "mobile")
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
  end

  test "show returns the key's details but never the key" do
    @family.create_ai_key!(provider: "gemini", api_key: "AIza-secret-5678", model: "gemini-2.5-flash", last_verified_at: Time.current)

    get api_v1_family_ai_key_url, headers: api_headers(@read_only_api_key)

    assert_response :success
    body = response.parsed_body
    assert_equal "gemini", body["provider"]
    assert_equal "gemini-2.5-flash", body["model"]
    assert_equal "5678", body["api_key_last4"]
    assert body["last_verified_at"].present?
    assert_not_includes response.body, "AIza-secret-5678"
    assert_not body.key?("api_key")
    assert_equal FamilyAiKey::FEATURES, body["features"]
  end

  test "put sets the features with the key, and changes them later without the key" do
    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "openai", api_key: "sk-first-0001", features: %w[chat categorize] } },
                                  headers: api_headers(@api_key), as: :json

    assert_response :created
    assert_equal %w[chat categorize], response.parsed_body["features"]

    Ai::Transport::Compatible.any_instance.expects(:probe).never
    put api_v1_family_ai_key_url, params: { family_ai_key: { features: %w[parse_capture detect_merchants] } },
                                  headers: api_headers(@api_key), as: :json

    assert_response :ok
    assert_equal %w[parse_capture detect_merchants enhance_merchants], response.parsed_body["features"]
    assert_equal "sk-first-0001", @family.reload.ai_key.api_key
  end

  test "put without a key can't change the provider, and rejects unknown features" do
    @family.create_ai_key!(provider: "openai", api_key: "sk-good-1111")

    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "gemini", features: %w[chat] } }, headers: api_headers(@api_key), as: :json
    assert_response :unprocessable_entity

    put api_v1_family_ai_key_url, params: { family_ai_key: { features: %w[embed] } }, headers: api_headers(@api_key), as: :json
    assert_response :unprocessable_entity
    assert_equal FamilyAiKey::FEATURES, @family.reload.ai_key.features
  end

  test "show is 404 without a key" do
    get api_v1_family_ai_key_url, headers: api_headers(@api_key)

    assert_response :not_found
    assert_equal "record_not_found", response.parsed_body["error"]
  end

  test "put adds a key after the provider accepts it, then replaces it" do
    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "openai", api_key: "sk-first-0001" } },
                                  headers: api_headers(@api_key), as: :json

    assert_response :created
    assert_equal({ "provider" => "openai", "model" => "gpt-4.1-mini", "api_key_last4" => "0001" },
                 response.parsed_body.slice("provider", "model", "api_key_last4"))

    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "gemini", api_key: "AIza-second-0002", model: "gemini-2.5-pro" } },
                                  headers: api_headers(@api_key), as: :json

    assert_response :ok
    assert_equal "0002", response.parsed_body["api_key_last4"]
    assert_equal 1, FamilyAiKey.where(family: @family).count
    assert_equal "AIza-second-0002", @family.reload.ai_key.api_key
  end

  test "put with a key the provider refuses changes nothing" do
    @family.create_ai_key!(provider: "openai", api_key: "sk-good-1111")
    Ai::Transport::Compatible.any_instance.stubs(:probe).raises(Ai::Error::Unauthorized.new("bad", status: 401))

    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "openai", api_key: "sk-bad-2222" } },
                                  headers: api_headers(@api_key), as: :json

    assert_response :unprocessable_entity
    body = response.parsed_body
    assert_equal "validation_failed", body["error"]
    assert_includes body["errors"].join, I18n.t("activerecord.errors.models.family_ai_key.attributes.api_key.refused")
    assert_not_includes response.body, "sk-bad-2222"
    assert_equal "sk-good-1111", @family.reload.ai_key.api_key
  end

  test "put rejects a missing key and an unknown provider" do
    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "openai" } }, headers: api_headers(@api_key), as: :json
    assert_response :unprocessable_entity

    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "custom", api_key: "k" } }, headers: api_headers(@api_key), as: :json
    assert_response :unprocessable_entity
    assert_nil @family.reload.ai_key
  end

  test "the base URL can't be set from the request" do
    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "openai", api_key: "sk-x", base_url: "https://evil.example/v1" } },
                                  headers: api_headers(@api_key), as: :json

    assert_response :created
    assert_equal Ai::Transport::Http::OPENAI_BASE, @family.reload.ai_key.base_url
  end

  test "delete removes the key" do
    @family.create_ai_key!(provider: "openai", api_key: "sk-good-1111")

    delete api_v1_family_ai_key_url, headers: api_headers(@api_key)

    assert_response :no_content
    assert_nil @family.reload.ai_key
  end

  test "writes need the read_write scope" do
    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "openai", api_key: "sk-x" } },
                                  headers: api_headers(@read_only_api_key), as: :json
    assert_response :forbidden
    assert_equal "insufficient_scope", response.parsed_body["error"]

    delete api_v1_family_ai_key_url, headers: api_headers(@read_only_api_key)
    assert_response :forbidden
  end

  test "is for family admins only" do
    member_key = create_api_key(users(:family_member), %w[read_write])

    get api_v1_family_ai_key_url, headers: api_headers(member_key)
    assert_response :forbidden

    put api_v1_family_ai_key_url, params: { family_ai_key: { provider: "openai", api_key: "sk-x" } },
                                  headers: api_headers(member_key), as: :json
    assert_response :forbidden
    assert_nil @family.reload.ai_key
  end

  test "requires authentication" do
    get api_v1_family_ai_key_url

    assert_response :unauthorized
  end

  private
    def create_api_key(user, scopes, source: "web")
      key = ApiKey.create!(user: user, name: "Key #{SecureRandom.hex(3)}", scopes: scopes, source: source,
                           display_key: "test_#{SecureRandom.hex(8)}")
      Redis.new.del("api_rate_limit:#{key.id}")
      key
    end

    def api_headers(api_key)
      { "X-Api-Key" => api_key.display_key }
    end
end

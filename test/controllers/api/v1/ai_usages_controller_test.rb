# frozen_string_literal: true

require "test_helper"

class Api::V1::AiUsagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @family = families(:dylan_family)
    @member = users(:family_member)
    @member.api_keys.active.destroy_all
    @read_key = ApiKey.create!(user: @member, name: "Read", scopes: %w[read], source: "mobile", display_key: "test_ro_#{SecureRandom.hex(8)}")
    Setting.ai_daily_free_tokens = 1_000
  end

  test "any family member reads the platform quota and the family key's usage" do
    @family.create_ai_key!(provider: "gemini", api_key: "AIza-family", features: %w[chat parse_capture])
    LlmUsage.create!(family: @family, provider: "openai", model: "gpt-4.1-mini", operation: "auto_categorize", prompt_tokens: 250, completion_tokens: 0, total_tokens: 250)
    LlmUsage.create!(family: @family, provider: "gemini", model: "gemini-2.5-flash", operation: "chat", prompt_tokens: 80, completion_tokens: 0,
                     total_tokens: 80, estimated_cost: 0.0004, metadata: { "key" => "family" })

    get api_v1_ai_usage_url, headers: api_headers(@read_key)

    assert_response :success
    body = response.parsed_body
    assert_equal({ "limited" => true, "used" => 250, "limit" => 1_000, "remaining" => 750 }, body["platform"].slice("limited", "used", "limit", "remaining"))
    assert_equal Ai::Quota.new(@family).resets_at.utc.iso8601, body["platform"]["resets_at"]
    assert_equal [ { "operation" => "auto_categorize", "tokens" => 250, "requests" => 1, "estimated_cost" => nil } ], body.dig("platform", "today", "by_operation")
    assert_equal %w[parse_capture chat], body.dig("family_key", "features")
    assert_equal 80, body.dig("family_key", "today", "tokens")
    assert_in_delta 0.0004, body.dig("family_key", "last_30_days", "estimated_cost")
    assert_not_includes response.body, "AIza-family"
  end

  test "family_key is null without a key" do
    get api_v1_ai_usage_url, headers: api_headers(@read_key)

    assert_response :success
    assert_nil response.parsed_body["family_key"]
  end

  test "requires authentication" do
    get api_v1_ai_usage_url

    assert_response :unauthorized
  end
end

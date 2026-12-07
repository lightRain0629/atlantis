require "test_helper"

class Ai::UsageSummaryTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @family.update!(timezone: "Asia/Ashgabat") # UTC+5
    Setting.ai_daily_free_tokens = 1_000
  end

  test "sums today's platform usage and the family key's today and over 30 days, by operation, with costs" do
    @family.create_ai_key!(provider: "gemini", api_key: "AIza-family")

    travel_to Time.utc(2026, 12, 7, 10, 0) do # 15:00 in Ashgabat
      usage(300, "chat")
      usage(100, "auto_categorize", at: Time.utc(2026, 12, 6, 18, 0)) # yesterday there: not today
      usage(50, "chat", key: true, cost: 0.002)
      usage(70, "parse_capture", key: true, cost: 0.001)
      usage(400, "chat", key: true, cost: 0.01, at: Time.utc(2026, 11, 7, 19, 0))  # Nov 8, midnight there: the 30th day
      usage(999, "chat", key: true, cost: 1, at: Time.utc(2026, 11, 7, 18, 59))  # Nov 7 there: outside
      usage(500, "chat", family: families(:empty))

      summary = Ai::UsageSummary.new(@family)

      assert_equal 300, summary.platform_used
      assert_equal 700, summary.platform_remaining
      assert_equal 1_000, summary.platform_limit
      assert_equal Time.utc(2026, 12, 7, 19, 0), summary.resets_at
      assert_equal 300, summary.platform_today.tokens
      assert_nil summary.platform_today.estimated_cost

      today = summary.family_key_today
      assert_equal 120, today.tokens
      assert_equal 2, today.requests
      assert_in_delta 0.003, today.estimated_cost
      assert_equal %w[parse_capture chat], today.by_operation.map(&:operation)

      month = summary.family_key_last_30_days
      assert_equal 520, month.tokens
      assert_equal [ [ "chat", 450 ], [ "parse_capture", 70 ] ], month.by_operation.map { [ _1.operation, _1.tokens ] }

      hash = summary.to_h
      assert_equal({ limited: true, used: 300, limit: 1_000, remaining: 700, resets_at: "2026-12-07T19:00:00Z" },
                   hash[:platform].except(:today))
      assert_equal %w[gemini gemini-2.5-flash], hash[:family_key].values_at(:provider, :model)
      assert_equal FamilyAiKey::FEATURES, hash[:family_key][:features]
      assert_equal 520, hash[:family_key][:last_30_days][:tokens]
    end
  end

  test "without a key there is no family key part, and a super admin's family isn't limited" do
    users(:family_admin).update!(role: :super_admin)
    summary = Ai::UsageSummary.new(@family)

    assert_not summary.family_key?
    assert_nil summary.to_h[:family_key]
    assert summary.platform_exempt?
    assert_equal({ limited: false, limit: nil, remaining: nil }, summary.to_h[:platform].slice(:limited, :limit, :remaining))
  end

  private
    def usage(tokens, operation, at: Time.current, family: @family, key: false, cost: nil)
      LlmUsage.create!(family:, provider: "openai", model: "gpt-4.1-mini", operation:, prompt_tokens: tokens, completion_tokens: 0,
                       total_tokens: tokens, estimated_cost: cost, created_at: at, metadata: key ? { "key" => "family" } : {})
    end
end

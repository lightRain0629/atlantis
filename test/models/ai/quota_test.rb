require "test_helper"

class Ai::QuotaTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @user = users(:family_admin)
    assert_not @family.users.super_admin.exists?
    Setting.ai_daily_free_tokens = 1_000
  end

  teardown do
    Setting.ai_daily_free_tokens = nil
  end

  test "counts the family's tokens since midnight in its timezone" do
    @family.update!(timezone: "Asia/Ashgabat") # UTC+5

    travel_to Time.utc(2026, 12, 6, 22, 0) do # 03:00 on Dec 7 in Ashgabat
      usage(300, at: Time.utc(2026, 12, 6, 18, 59)) # 23:59 on Dec 6 there: yesterday
      usage(200, at: Time.utc(2026, 12, 6, 19, 0))  # midnight there: today
      usage(50, at: Time.utc(2026, 12, 6, 21, 0))
      usage(999, at: Time.utc(2026, 12, 6, 21, 0), family: families(:empty))

      quota = Ai::Quota.new(@family)

      assert_equal 250, quota.used
      assert_equal 750, quota.remaining
      assert_equal Time.utc(2026, 12, 7, 19, 0), quota.resets_at
      assert_not quota.exceeded?
    end
  end

  test "a family without a timezone runs on UTC days" do
    @family.update_column(:timezone, nil)

    travel_to Time.utc(2026, 12, 7, 0, 30) do
      usage(400, at: Time.utc(2026, 12, 6, 23, 59))
      usage(100, at: Time.utc(2026, 12, 7, 0, 0))

      quota = Ai::Quota.new(@family)

      assert_equal 100, quota.used
      assert_equal Time.utc(2026, 12, 8), quota.resets_at
    end
  end

  test "leaves out calls on the family's own key and counts failed requests" do
    usage(5_000, metadata: { "key" => "family" })
    usage(600, status: "failed", metadata: { "error" => "timeout" })
    usage(400, metadata: { "key" => "platform" })

    quota = Ai::Quota.new(@family)

    assert_equal 1_000, quota.used
    assert_equal 0, quota.remaining
    assert quota.exceeded?
  end

  test "the allowance comes from the setting, the default when cleared" do
    Setting.ai_daily_free_tokens = nil
    assert_equal Ai::Quota::DEFAULT_DAILY_FREE_TOKENS, Ai::Quota.new(@family).limit

    Setting.ai_daily_free_tokens = 0
    assert Ai::Quota.new(@family).exceeded?, "0 leaves nothing free"
  end

  test "a family with a super admin isn't limited" do
    usage(5_000)
    @user.update!(role: :super_admin)

    quota = Ai::Quota.new(@family)

    assert quota.exempt?
    assert_not quota.exceeded?
    assert_nil quota.limit
    assert_nil quota.remaining
  end

  test "a family with its own AI key is still limited for the features the key doesn't serve" do
    use_ai_routes(parse_capture: %w[openai/gpt-4.1-mini])
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    @family.create_ai_key!(provider: "gemini", api_key: "AIza-family-key", features: %w[parse_capture])
    usage(1_000)

    assert_not Ai::Quota.new(@family).exempt?
    assert_equal :quota_exceeded, Ai.availability(:chat, family: @family, user: @user).reason
    assert_equal :quota_exceeded, Ai.availability(:categorize, family: @family).reason
    assert Capture::LlmProviderChain.new(family: @family.reload, user: @user).available?, "capture parsing runs on the family's key"
  end

  test "for keeps one quota per family until a usage row is written" do
    quota = Ai::Quota.for(@family)
    assert_equal 0, quota.used
    assert_same quota, Ai::Quota.for(@family)
    assert_not_same quota, Ai::Quota.for(families(:empty))

    usage(1_000)

    assert_not_same quota, Ai::Quota.for(@family)
    assert_equal 1_000, Ai::Quota.for(@family).used
    assert Ai::Quota.for(@family).exceeded?
  end

  test "for starts over on the next day and after Current resets" do
    travel_to Time.utc(2026, 12, 7, 10, 0)
    quota = Ai::Quota.for(@family)

    travel_to quota.resets_at
    assert_not_same quota, Ai::Quota.for(@family)

    quota = Ai::Quota.for(@family)
    Current.reset
    assert_not_same quota, Ai::Quota.for(@family)
  end

  test "the router sums usage once for many resolves" do
    use_ai_routes
    quota = Ai::Quota.new(@family)
    Ai::Quota.expects(:new).with(@family).once.returns(quota)

    3.times { Ai.available?(:categorize, family: @family) }
    Ai.available?(:chat, family: @family, user: @user)
  end

  test "a family over its allowance gets quota_exceeded for every AI feature" do
    use_ai_routes(parse_capture: %w[openai/gpt-4.1-mini])
    Ai::Routes.features.each { |feature| assert Ai.available?(feature, family: @family, user: @user), feature }

    usage(1_000)

    Ai::Routes.features.each do |feature|
      availability = Ai.availability(feature, family: @family, user: @user)
      assert_equal :quota_exceeded, availability.reason, feature
      assert_nil Ai.plan(feature, family: @family, user: @user), feature
    end
    assert_not Ai.available?(:categorize, family: @family)
    assert Ai.available?(:categorize, family: families(:empty)), "a family with a super admin keeps going"
  end

  test "an unconfigured feature stays not_configured over the allowance" do
    use_no_ai
    usage(1_000)

    assert_equal :not_configured, Ai.availability(:parse_capture, family: @family, user: @user).reason
  end

  test "the quota message says when it starts over and, to an instance admin, where to raise it" do
    availability = Ai::Availability.unavailable(:parse_capture, :quota_exceeded)

    assert_includes availability.message_for(users(:family_member)), "Quick capture is paused"
    assert_not_includes availability.message_for(users(:family_member)), "Settings"
    assert_includes availability.message_for(users(:sure_support_staff)), "Settings → Self-Hosting"
  end

  private
    def usage(tokens, at: Time.current, family: @family, status: "succeeded", metadata: {})
      LlmUsage.create!(family:, provider: "openai", model: "gpt-4.1-mini", operation: "parse_capture",
                       prompt_tokens: tokens, completion_tokens: 0, total_tokens: tokens,
                       status:, metadata:, created_at: at)
    end
end

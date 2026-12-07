require "test_helper"

# The compact, read-only AI usage line members see on the chat page.
class ChatsAiUsageTest < ActionDispatch::IntegrationTest
  setup do
    @member = users(:family_member)
    @family = @member.family
    @member.update!(ai_enabled: true)
    Setting.ai_daily_free_tokens = 1_000
    sign_in @member
  end

  test "shows the free allowance left and the family key's usage today" do
    LlmUsage.create!(family: @family, provider: "openai", model: "gpt-4.1-mini", operation: "chat", prompt_tokens: 400, completion_tokens: 0, total_tokens: 400)
    @family.create_ai_key!(provider: "gemini", api_key: "AIza-family")

    get chats_url

    assert_response :success
    assert_select "#ai-usage-note", text: /600 of 1,000 tokens left.*key: 0 tokens today/m
  end

  test "says nothing for an unlimited family without a key" do
    users(:family_admin).update!(role: :super_admin)

    get chats_url

    assert_response :success
    assert_select "#ai-usage-note", count: 0
  end
end

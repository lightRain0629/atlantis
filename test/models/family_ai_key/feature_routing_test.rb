require "test_helper"

# Features a family's own key serves run on it (router plan, provider, model,
# no quota); the others stay on the platform; a failing key never falls back.
class FamilyAiKey::FeatureRoutingTest < ActiveSupport::TestCase
  include EntriesTestHelper, ActiveJob::TestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    Setting.ai_daily_free_tokens = 1_000
    @family.llm_usages.create!(provider: "openai", model: "gpt-4.1", operation: "chat", prompt_tokens: 1_000, completion_tokens: 0, total_tokens: 1_000)
    @key = @family.create_ai_key!(provider: "gemini", api_key: "AIza-family", model: "gemini-2.5-flash", features: %w[chat detect_merchants bill_setup extract_pdf])
    @family.reload
  end

  test "the router plans a served feature on the key, without platform AI and over the quota" do
    use_no_ai
    assert Ai::Quota.for(@family).exceeded?

    plan = Ai.plan(:chat, family: @family, user: @user)

    assert_equal "family_gemini", plan.route.endpoint.name
    assert_equal "gemini-2.5-flash", plan.model.name
    assert Ai.available?(:enhance_merchants, family: @family), "enhancement follows detection"
    assert_equal :not_configured, Ai.availability(:categorize, family: @family).reason, "a feature the key doesn't serve stays on the platform"
  end

  test "a feature the key doesn't serve runs on the platform and counts toward the quota" do
    use_ai_routes(parse_capture: %w[openai/gpt-4.1-mini])

    assert_equal :quota_exceeded, Ai.availability(:categorize, family: @family).reason
    assert_equal :quota_exceeded, Ai.availability(:parse_capture, family: @family, user: @user).reason
  end

  test "consent still applies on the key" do
    use_no_ai
    @user.update!(ai_enabled: false)

    assert_equal :user_disabled, Ai.availability(:chat, family: @family, user: @user).reason
  end

  test "each served feature runs on the key: generations on its route, chat and capture on its provider" do
    use_no_ai
    @key.update!(features: FamilyAiKey::FEATURES)
    @family.reload

    (FamilyAiKey::FEATURES - %w[chat parse_capture]).each do |feature|
      assert_equal "family_gemini", Ai.plan(feature.to_sym, family: @family, user: @user)&.route&.endpoint&.name, "#{feature} runs on the key"
    end
    assert_kind_of FamilyAiKey::LlmProvider, FamilyAiKey.provider_for(@family, :chat)
    assert_kind_of FamilyAiKey::LlmProvider, FamilyAiKey.provider_for(@family, :parse_capture)
    assert_equal "gemini-2.5-flash", Chat.default_model(@family)
  end

  test "usage on the key's endpoint is the family's, so the quota leaves it out" do
    row = @family.llm_usages.create!(provider: "family_gemini", model: "gemini-2.5-flash", operation: "detect_merchants",
                                     prompt_tokens: 5_000, completion_tokens: 0, total_tokens: 5_000)

    assert_equal "family", row.metadata["key"]
    assert_includes LlmUsage.on_family_key, row
  end

  test "chat on the key answers with the key's model over the quota, and its usage is the family's" do
    use_no_ai
    chat = @user.chats.start!("Hello", model: "gpt-4.1")
    user_message = chat.messages.find_by!(type: "UserMessage")
    pending = chat.messages.find_by!(type: "AssistantMessage", status: "pending")
    OpenAI::Client.any_instance.expects(:chat).with { |parameters:| parameters[:model] == "gemini-2.5-flash" }.returns(
      "id" => "chatcmpl-1", "model" => "gemini-2.5-flash",
      "choices" => [ { "message" => { "role" => "assistant", "content" => "Hi there" } } ],
      "usage" => { "prompt_tokens" => 30, "completion_tokens" => 4, "total_tokens" => 34 }
    )

    assert_difference -> { @family.llm_usages.on_family_key.count }, 1 do
      AssistantResponseJob.perform_now(user_message, pending)
    end

    reply = chat.messages.where(type: "AssistantMessage").sole
    assert_equal "Hi there", reply.content
    assert_equal "gemini-2.5-flash", reply.ai_model
    assert_nil chat.reload.error
  end

  test "a failing key fails chat with the fix-or-remove message, without the platform" do
    use_ai_routes
    chat = @user.chats.start!("Hello", model: "gpt-4.1")
    user_message = chat.messages.find_by!(type: "UserMessage")
    pending = chat.messages.find_by!(type: "AssistantMessage", status: "pending")
    OpenAI::Client.any_instance.stubs(:chat).raises(Faraday::UnauthorizedError.new("Unauthorized", { status: 401 }))
    Provider::Registry.expects(:get_provider).never

    AssistantResponseJob.perform_now(user_message, pending)

    assert_equal I18n.t("family_ai_key.errors.failed", reason: I18n.t("family_ai_key.failure_reasons.unauthorized")),
                 chat.reload.presentable_error_message
  end

  test "a failing key fails a generation without the platform" do
    use_no_ai
    account = @family.accounts.create!(name: "Key test", balance: 100, currency: "USD", accountable: Depository.new)
    transaction = create_transaction(account: account, name: "Coffee shop").transaction
    requests = stub_ai(:detect_merchants, raises: Ai::Error::NoCredit)
    Provider::Registry.expects(:preferred_llm_provider).never

    Ai::GenerationJob.perform_now(:detect_merchants, ai_run_args(:detect_merchants, ids: [ transaction.id ], family: @family))

    assert_equal [ "family_gemini" ], requests.map { _1.model.endpoint.name }.uniq
    assert_nil transaction.reload.merchant
  end
end

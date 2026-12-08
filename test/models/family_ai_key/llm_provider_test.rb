require "test_helper"

class FamilyAiKey::LlmProviderTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @key = @family.create_ai_key!(provider: "gemini", api_key: "AIza-family", model: "gemini-2.5-flash-lite")
    @provider = @key.llm_provider
  end

  test "answers with the key's model whatever model the caller names, and marks its usage as the family's" do
    OpenAI::Client.any_instance.expects(:chat).with { |parameters:| parameters[:model] == "gemini-2.5-flash-lite" }.returns(chat_completion("Hello"))

    response = @provider.chat_response("hi", model: "gpt-4.1", family: @family)

    assert response.success?
    assert_equal "Hello", response.data.messages.first.output_text
    usage = @family.llm_usages.order(:created_at).last
    assert_equal "family", usage.metadata["key"]
    assert_equal "gemini-2.5-flash-lite", usage.model
    assert_equal 0, Ai::Quota.new(@family).used, "calls on the family's key don't count"
  end

  test "usage written outside a family key call isn't marked" do
    usage = @family.llm_usages.create!(provider: "openai", model: "gpt-4.1", operation: "chat", prompt_tokens: 1, completion_tokens: 1, total_tokens: 2)

    assert_nil usage.metadata["key"]
    assert_nil Current.family_ai_key_call
  end

  test "a refused key comes back as a FailedError asking to fix or remove it, and is logged" do
    OpenAI::Client.any_instance.stubs(:chat).raises(Faraday::UnauthorizedError.new("Unauthorized", { status: 401, body: "bad key" }))

    response = nil
    assert_difference -> { DebugLogEntry.where(category: "family_ai_key", level: "error").count }, 1 do
      response = @provider.chat_response("hi", model: "gpt-4.1", family: @family)
    end

    assert_not response.success?
    assert_kind_of FamilyAiKey::FailedError, response.error
    assert_equal :unauthorized, response.error.failure_code
    assert_equal I18n.t("family_ai_key.errors.failed", reason: I18n.t("family_ai_key.failure_reasons.unauthorized")), response.error.message
    assert_equal "family", @family.llm_usages.order(:created_at).last.metadata["key"], "the failed request's row is the family's too"
  end

  test "an unusable answer is an ordinary failure, not a key failure" do
    OpenAI::Client.any_instance.stubs(:chat).raises(Faraday::ParsingError.new("unexpected token"))

    response = @provider.chat_response("hi", model: "gpt-4.1", family: @family)

    assert_not response.success?
    assert_not_kind_of FamilyAiKey::FailedError, response.error
    assert_equal :invalid_output, response.error.failure_code
  end

  test "a provider that doesn't answer asks to try again, not to fix the key" do
      assert_match(/didn't answer.*Try again/, FamilyAiKey::FailedError.new(:timeout).message)
      assert_match(/Fix the key/, FamilyAiKey::FailedError.new(:unauthorized).message)
      assert_match(/Try again in a moment/, Capture::FamilyAiKeyFailedError.new(reason: :timeout).message)
      assert_match(/Fix the key/, Capture::FamilyAiKeyFailedError.new(reason: :no_credit).message)
    end

  private
    def chat_completion(text)
      {
        "id" => "chatcmpl-1", "model" => "gemini-2.5-flash-lite",
        "choices" => [ { "message" => { "role" => "assistant", "content" => text } } ],
        "usage" => { "prompt_tokens" => 20, "completion_tokens" => 5, "total_tokens" => 25 }
      }
    end
end

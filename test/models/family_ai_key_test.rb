require "test_helper"

class FamilyAiKeyTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
  end

  test "verifies the key with a chat probe on the provider's own endpoint before saving" do
    Ai::Transport::Compatible.any_instance.expects(:probe).with do |model, check, timeout:|
      model.name == "gemini-2.5-flash" && check == :chat && timeout == FamilyAiKey::VERIFY_TIMEOUT &&
        model.endpoint.base_url == "https://generativelanguage.googleapis.com/v1beta/openai" &&
        model.endpoint.api_key == "AIza-test-1234"
    end.returns("OK")

    key = @family.create_ai_key!(provider: "gemini", api_key: " AIza-test-1234 ")

    assert_equal "gemini-2.5-flash", key.model, "the provider's default model when none is given"
    assert_equal "AIza-test-1234", key.reload.api_key
    assert_equal "1234", key.api_key_last4
    assert_not_nil key.last_verified_at
  end

  test "an invalid key isn't saved" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).raises(Ai::Error::Unauthorized.new("bad key", status: 401))

    key = @family.build_ai_key(provider: "openai", api_key: "sk-wrong")

    assert_not key.save
    assert key.errors.of_kind?(:api_key, :refused)
    assert_equal 0, FamilyAiKey.where(family: @family).count
  end

  test "maps each failure of the test call onto the field and reason the form shows" do
    {
      Ai::Error::NoCredit => [ :api_key, :no_credit ],
      Ai::Error::ModelMissing => [ :model, :model_missing ],
      Ai::Error::Timeout => [ :api_key, :unreachable ],
      Ai::Error::Refused => [ :api_key, :unverified ]
    }.each do |error, (attribute, kind)|
      Ai::Transport::Compatible.any_instance.stubs(:probe).raises(error.new("failed"))
      key = FamilyAiKey.new(family: @family, provider: "openai", api_key: "sk-test")

      assert_not key.valid?, error.name
      assert key.errors.of_kind?(attribute, kind), "#{error.name} → #{attribute}: #{kind}"
    end
  end

  test "an answer without text still proves the key works" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).raises(Ai::Error::InvalidOutput.new("the chat probe returned no text"))

    assert FamilyAiKey.new(family: @family, provider: "gemini", api_key: "AIza-test").valid?
  end

  test "rejects unknown providers and odd model names without calling anyone" do
    Ai::Transport::Compatible.any_instance.expects(:probe).never

    key = FamilyAiKey.new(family: @family, provider: "custom", api_key: "k", model: "gpt-4.1")
    assert_not key.valid?
    assert key.errors.of_kind?(:provider, :inclusion)

    key = FamilyAiKey.new(family: @family, provider: "openai", api_key: "k", model: "https://evil.example/v1 x")
    assert_not key.valid?
    assert key.errors.of_kind?(:model, :invalid)
  end

  test "checks again only when the key, provider or model changes" do
    Ai::Transport::Compatible.any_instance.expects(:probe).twice.returns("OK")
    key = @family.create_ai_key!(provider: "openai", api_key: "sk-test")

    key.touch
    key.update!(model: "gpt-4.1")
  end

  test "builds its parsing provider on the provider's endpoint, without the instance's extra headers" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    key = @family.create_ai_key!(provider: "gemini", api_key: "AIza-test", model: "gemini-2.5-flash-lite")

    with_env_overrides("OPENAI_EXTRA_HEADERS" => { "X-Gateway-Token" => "platform-secret" }.to_json) do
      provider = key.llm_provider

      assert_kind_of Provider::Openai, provider
      assert_equal "gemini-2.5-flash-lite", provider.default_model
      assert_equal "https://generativelanguage.googleapis.com/v1beta/openai", provider.send(:client).uri_base
      assert_empty provider.send(:client).extra_headers.to_h
    end
  end
end

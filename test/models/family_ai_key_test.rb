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

    key = @family.build_ai_key(provider: "gemini", api_key: " AIza-test-1234 ")
    assert key.verify_and_save

    assert_equal "gemini-2.5-flash", key.model, "the provider's default model when none is given"
    assert_equal "AIza-test-1234", key.reload.api_key
    assert_equal "1234", key.api_key_last4
    assert_not_nil key.last_verified_at
  end

  test "an invalid key isn't saved" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).raises(Ai::Error::Unauthorized.new("bad key", status: 401))

    key = @family.build_ai_key(provider: "openai", api_key: "sk-wrong")

    assert_not key.verify_and_save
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

      assert_not key.verify_and_save, error.name
      assert key.errors.of_kind?(attribute, kind), "#{error.name} → #{attribute}: #{kind}"
    end
  end

  test "an answer without text still proves the key works" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).raises(Ai::Error::InvalidOutput.new("the chat probe returned no text"))

    assert FamilyAiKey.new(family: @family, provider: "gemini", api_key: "AIza-test").verify_and_save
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
    key = @family.build_ai_key(provider: "openai", api_key: "sk-test")
    assert key.verify_and_save

    key.touch
    key.features = %w[chat]
    assert key.verify_and_save
    key.model = "gpt-4.1"
    assert key.verify_and_save
  end

  test "calls the provider outside the database transaction that saves the key" do
    baseline = ActiveRecord::Base.connection.open_transactions
    Ai::Transport::Compatible.any_instance.expects(:probe).with { ActiveRecord::Base.connection.open_transactions == baseline }.returns("OK")

    assert @family.build_ai_key(provider: "openai", api_key: "sk-test").verify_and_save
  end

  test "a key saved for the family at the same moment fails with an error, not an exception" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    key = @family.build_ai_key(provider: "openai", api_key: "sk-test")
    key.stubs(:save).raises(ActiveRecord::RecordNotUnique)

    assert_not key.verify_and_save
    assert key.errors.of_kind?(:base, :already_added)
  end

  test "a gemini key refused with a 400 shows as refused, not unverified" do
    error = Ai::Error.from_status(400, "API key not valid. Please pass a valid API key.",
                                  body: { error: { status: "INVALID_ARGUMENT", details: [ { reason: "API_KEY_INVALID" } ] } })
    assert_kind_of Ai::Error::Unauthorized, error
    Ai::Transport::Compatible.any_instance.stubs(:probe).raises(error)

    key = @family.build_ai_key(provider: "gemini", api_key: "AIza-bad")
    assert_not key.verify_and_save
    assert key.errors.of_kind?(:api_key, :refused)
  end

  test "switching provider without naming a model takes the new provider's default" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    key = @family.create_ai_key!(provider: "openai", api_key: "sk-test", model: "gpt-4.1")

    key.assign_attributes(provider: "gemini", api_key: "AIza-test", model: "gpt-4.1")
    assert key.verify_and_save
    assert_equal "gemini-2.5-flash", key.reload.model

    key.assign_attributes(provider: "openai", api_key: "sk-test", model: "gpt-4.1-nano")
    assert key.verify_and_save
    assert_equal "gpt-4.1-nano", key.reload.model
  end

  test "serves every LLM feature by default, merchants together, and only known ones" do
    key = @family.create_ai_key!(provider: "openai", api_key: "sk-test")
    assert_equal FamilyAiKey::FEATURES, key.features

    key.update!(features: [ "chat", "detect_merchants", "" ])
    assert_equal %w[chat detect_merchants enhance_merchants], key.features
    key.update!(features: %w[enhance_merchants])
    assert_empty key.features, "enhancement follows detection"

    key.features = %w[embed]
    assert_not key.valid?
    assert key.errors.of_kind?(:features, :inclusion)
  end

  test "provider_for gives the key's provider only for the features it serves" do
    key = @family.create_ai_key!(provider: "gemini", api_key: "AIza-test", features: %w[chat])

    provider = FamilyAiKey.provider_for(@family.reload, :chat)
    assert_kind_of FamilyAiKey::LlmProvider, provider
    assert_equal "gemini-2.5-flash", provider.default_model
    assert_nil FamilyAiKey.provider_for(@family, :categorize)
    assert_nil FamilyAiKey.provider_for(families(:empty), :chat)

    key.update!(features: %w[categorize chat])
    Ai::LegacyEnvConfig.stubs(:categorization_provider).returns("jev")
    assert_not @family.reload.ai_key.serves?(:categorize), "Jev keeps categorizing when the instance uses it"
    @family.stubs(:chat_mode_external?).returns(true)
    assert_not @family.ai_key.serves?(:chat), "an external assistant keeps answering chat"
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

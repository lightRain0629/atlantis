require "test_helper"

class Settings::AiKeysControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:family_admin)
    @family = @admin.family
    sign_in @admin
  end

  test "offers the form when the family has no key" do
    get settings_ai_key_path

    assert_response :success
    assert_includes response.body, I18n.t("settings.ai_keys.show.add_title")
    assert_select "input[type=password][name='family_ai_key[api_key]']"
    FamilyAiKey::CHOICES.each do |feature|
      assert_select "input[type=checkbox][name='family_ai_key[features][]'][value='#{feature}'][checked]"
    end
    assert_includes response.body, I18n.t("settings.ai_keys.usage.add_key_hint")
  end

  test "adds a key for the chosen features only" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")

    patch settings_ai_key_path, params: { family_ai_key: { provider: "openai", api_key: "sk-new-0001", features: [ "", "chat", "", "detect_merchants" ] } }

    assert_redirected_to settings_ai_key_path
    assert_equal %w[chat detect_merchants enhance_merchants], @family.reload.ai_key.features
  end

  test "changes the features of a saved key without the key and without checking it again" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    @family.create_ai_key!(provider: "openai", api_key: "sk-good-1111")
    Ai::Transport::Compatible.any_instance.expects(:probe).never

    get settings_ai_key_path
    assert_select "input[type=checkbox][name='family_ai_key[features][]'][value='chat'][checked]", count: 1

    patch settings_ai_key_path, params: { family_ai_key: { features: [ "", "parse_capture", "" ] } }

    assert_redirected_to settings_ai_key_path
    key = @family.reload.ai_key
    assert_equal %w[parse_capture], key.features
    assert_equal "sk-good-1111", key.api_key
  end

  test "shows today's free allowance next to the key's usage" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    @family.create_ai_key!(provider: "gemini", api_key: "AIza-1111")
    LlmUsage.create!(family: @family, provider: "gemini", model: "gemini-2.5-flash", operation: "chat", prompt_tokens: 4_321, completion_tokens: 0,
                     total_tokens: 4_321, metadata: { "key" => "family" })

    get settings_ai_key_path

    assert_response :success
    assert_includes response.body, I18n.t("settings.ai_keys.usage.platform_title")
    assert_includes response.body, I18n.t("settings.ai_keys.usage.family_key_title")
    assert_includes response.body, "4,321"
    assert_not_includes response.body, I18n.t("settings.ai_keys.usage.add_key_hint")
  end

  test "the form doesn't carry the saved model into another provider" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    @family.create_ai_key!(provider: "openai", api_key: "sk-good-1111", model: "gpt-4.1")

    get settings_ai_key_path
    assert_select "input[name='family_ai_key[model]']:not([value])"

    patch settings_ai_key_path, params: { family_ai_key: { provider: "gemini", api_key: "AIza-new-2222", model: "" } }
    assert_equal "gemini-2.5-flash", @family.reload.ai_key.model
  end

  test "adds a key after the provider accepts it, then shows only its last 4 characters" do
    Ai::Transport::Compatible.any_instance.expects(:probe).returns("OK")

    patch settings_ai_key_path, params: { family_ai_key: { provider: "gemini", api_key: "AIza-secret-9876", model: "" } }

    assert_redirected_to settings_ai_key_path
    key = @family.reload.ai_key
    assert_equal "gemini", key.provider
    assert_equal "gemini-2.5-flash", key.model

    follow_redirect!
    assert_includes response.body, "•••• 9876"
    assert_not_includes response.body, "AIza-secret-9876"
  end

  test "keeps the saved key when a replacement is refused" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    @family.create_ai_key!(provider: "openai", api_key: "sk-good-1111")
    Ai::Transport::Compatible.any_instance.stubs(:probe).raises(Ai::Error::Unauthorized.new("bad", status: 401))

    patch settings_ai_key_path, params: { family_ai_key: { provider: "gemini", api_key: "AIza-bad-2222" } }

    assert_response :unprocessable_entity
    assert_includes response.body, I18n.t("activerecord.errors.models.family_ai_key.attributes.api_key.refused")
    assert_not_includes response.body, "AIza-bad-2222"
    assert_includes response.body, "•••• 1111"
    assert_equal "sk-good-1111", @family.reload.ai_key.api_key
  end

  test "removes the key" do
    Ai::Transport::Compatible.any_instance.stubs(:probe).returns("OK")
    @family.create_ai_key!(provider: "openai", api_key: "sk-good-1111")

    delete settings_ai_key_path

    assert_redirected_to settings_ai_key_path
    assert_nil @family.reload.ai_key
  end

  test "is for family admins only" do
    sign_in users(:family_member)

    get settings_ai_key_path
    assert_redirected_to accounts_path

    patch settings_ai_key_path, params: { family_ai_key: { provider: "openai", api_key: "sk-x" } }
    assert_redirected_to accounts_path
    assert_nil @family.reload.ai_key
  end
end

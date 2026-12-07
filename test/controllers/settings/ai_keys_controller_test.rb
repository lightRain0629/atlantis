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

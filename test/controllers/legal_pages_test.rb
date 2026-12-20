require "test_helper"

class LegalPagesTest < ActionDispatch::IntegrationTest
  # The routes read LEGAL_* when they load; load them before any test so
  # /privacy and /terms keep their unset-variable routes.
  setup { Rails.application.reload_routes_unless_loaded }

  test "privacy and terms show this installation's own text without signing in" do
    get "/privacy"
    assert_response :ok
    assert_select "h1", text: "Privacy Policy"
    assert_includes response.body, "n.umyt@proton.me"
    assert_no_match(/will be displayed here/, response.body)

    get "/terms"
    assert_response :ok
    assert_select "h1", text: "Terms of Service"
  end

  test "the pages follow the reader's language" do
    get "/privacy", headers: { "Accept-Language" => "ru" }
    assert_select "h1", text: "Политика конфиденциальности"
  end

  test "a missing translation falls back to English and an unknown page has no source" do
    assert_equal LegalPage.source(:terms, :en), LegalPage.source(:terms, :de)
    assert_nil LegalPage.source(:secrets, :en)
  end

  test "the footer links to the pages" do
    get new_session_path

    assert_select "footer a[href='/privacy']", text: "Privacy Policy"
    assert_select "footer a[href='/terms']", text: "Terms of Service"
  end
end

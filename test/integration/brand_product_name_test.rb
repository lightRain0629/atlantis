require "test_helper"

# Hardcoded product names in views read PRODUCT_NAME (docs/personal/branding.md).
class BrandProductNameTest < ActionDispatch::IntegrationTest
  setup do
    @original_name = Rails.configuration.x.product_name
    Rails.configuration.x.product_name = "Atlantis"
  end

  teardown do
    Rails.configuration.x.product_name = @original_name
  end

  test "the OAuth sign-in page names the product" do
    sign_in users(:empty)
    oauth_app = Doorkeeper::Application.create!(name: "MCP client", redirect_uri: "https://client.example.com/callback", scopes: "read")

    get "/oauth/authorize", params: { client_id: oauth_app.uid, redirect_uri: oauth_app.redirect_uri, response_type: "code", scope: "read" }

    assert_response :success
    assert_select "h2", text: "Atlantis Authorization"
    assert_no_match(/Sure Authorization/, response.body)
  end

  test "the support access bar names the product" do
    sign_in users(:family_member)

    get root_path

    assert_response :success
    assert_match "Someone from the Atlantis team is currently viewing your data.", response.body
  end

  test "a pending support request names the product" do
    impersonation_sessions(:in_progress).update!(status: :pending)
    sign_in users(:family_member)

    get root_path

    assert_response :success
    assert_match "Atlantis support staff has requested access to your account", response.body
  end
end

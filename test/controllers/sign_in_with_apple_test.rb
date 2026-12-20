require "test_helper"

class SignInWithAppleTest < ActionDispatch::IntegrationTest
  APPLE = { id: "apple", strategy: "apple", name: "apple" }.freeze

  test "the sign-in page shows Apple when it is configured" do
    AuthConfig.stubs(:sso_providers).returns([ APPLE ])

    get new_session_path

    assert_response :ok
    assert_select "form[action='/auth/apple'] button", text: "Sign in with Apple"
  end

  test "the mobile app lists Apple with its label" do
    AuthConfig.stubs(:sso_providers).returns([ APPLE ])

    get "/api/v1/auth/sso_providers"

    assert_response :ok
    assert_equal [ { "name" => "apple", "strategy" => "apple", "label" => "Sign in with Apple" } ], response.parsed_body["providers"]
  end
end

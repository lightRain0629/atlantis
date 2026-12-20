require "test_helper"

# Signing up from an invitation with Google or Apple (SsoInvitation).
class SsoSignUpTest < ActionDispatch::IntegrationTest
  PROVIDERS = [
    { id: "google", name: "google_oauth2", strategy: "google_oauth2" },
    { id: "apple", name: "apple", strategy: "apple" }
  ].freeze

  setup do
    AuthConfig.stubs(:sso_providers).returns(PROVIDERS)
    AuthConfig.stubs(:jit_link_only?).returns(true)
    @family = families(:dylan_family)
    @invitation = @family.invitations.create!(email: "invitee@example.com", role: "member", inviter: users(:family_admin))
  end

  teardown do
    OmniAuth.config.mock_auth[:google_oauth2] = nil
  end

  test "an invitation's sign-up page offers Google and Apple, carrying the invitation" do
    get new_registration_path(invitation: @invitation.token)

    assert_response :ok
    query = { invitation: @invitation.token }.to_query
    assert_select "form[action='/auth/google_oauth2?#{query}'] button", text: "Sign up with Google"
    assert_select "form[action='/auth/apple?#{query}'] button", text: "Sign up with Apple"
  end

  test "the invitation link's first page offers Google and Apple too" do
    get accept_invitation_path(@invitation.token)

    assert_response :ok
    query = { invitation: @invitation.token }.to_query
    assert_select "form[action='/auth/google_oauth2?#{query}'] button", text: "Sign up with Google"
    assert_select "form[action='/auth/apple?#{query}'] button", text: "Sign up with Apple"
  end

  test "without an invitation, link-only mode offers no SSO sign-up" do
    get new_registration_path

    assert_select "form[action^='/auth/']", count: 0
  end

  test "signing up from an invitation with another provider email joins the family under the invited email" do
    OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
      provider: "google_oauth2", uid: "google-uid-7",
      info: { email: "someone.else@gmail.com", first_name: "In", last_name: "Vitee" }
    )

    post "/auth/google_oauth2?#{{ invitation: @invitation.token }.to_query}"
    follow_redirect!
    assert_redirected_to link_oidc_account_path

    follow_redirect!
    assert_select "form[action='#{create_user_oidc_account_path}']"

    post create_user_oidc_account_path
    assert_redirected_to root_path

    user = User.find_by!(email: "invitee@example.com")
    assert_equal @family, user.family
    assert_equal "member", user.role
    assert_equal [ [ "google_oauth2", "google-uid-7" ] ], user.oidc_identities.pluck(:provider, :uid)
    assert @invitation.reload.accepted_at.present?
    assert_nil User.find_by(email: "someone.else@gmail.com")
  end

  test "a sign-in that didn't start from an invitation can't create an account in link-only mode" do
    OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
      provider: "google_oauth2", uid: "google-uid-8", info: { email: "stranger@gmail.com" }
    )

    post "/auth/google_oauth2"
    follow_redirect!
    follow_redirect!
    post create_user_oidc_account_path

    assert_redirected_to new_session_path
    assert_nil User.find_by(email: "stranger@gmail.com")
  end

  test "an invitation already used can't be reused through SSO" do
    token = @invitation.token
    @invitation.update!(accepted_at: Time.current)
    OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
      provider: "google_oauth2", uid: "google-uid-9", info: { email: "late@gmail.com" }
    )

    post "/auth/google_oauth2?#{{ invitation: token }.to_query}"
    follow_redirect!
    follow_redirect!
    post create_user_oidc_account_path

    assert_redirected_to new_session_path
    assert_nil User.find_by(email: "invitee@example.com")
  end
end

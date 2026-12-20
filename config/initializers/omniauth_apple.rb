# frozen_string_literal: true

# Sign in with Apple (see docs/personal/sign-in-with-apple.md). Registered
# only when all four APPLE_SIGN_IN_* settings are present; the strategy and
# the form_post bridge live in lib/apple_sign_in and are loaded once here,
# like the other boot-time middleware, instead of being autoloaded.
apple_lib = Rails.root.join("lib/apple_sign_in")
Rails.autoloaders.main.ignore(apple_lib)
require apple_lib.join("strategy").to_s
require apple_lib.join("form_post_bridge").to_s

apple = {
  services_id: ENV["APPLE_SIGN_IN_SERVICES_ID"].presence,
  team_id: ENV["APPLE_SIGN_IN_TEAM_ID"].presence,
  key_id: ENV["APPLE_SIGN_IN_KEY_ID"].presence,
  # The .p8 key's PEM; "\n" escapes allow keeping it on one line in .env.
  private_key: ENV["APPLE_SIGN_IN_PRIVATE_KEY"].presence&.gsub("\\n", "\n")
}

if apple.values.all?
  Rails.application.config.middleware.insert_before OmniAuth::Builder, AppleSignIn::FormPostBridge

  Rails.application.config.middleware.use OmniAuth::Builder do
    provider AppleSignIn::Strategy, apple[:services_id], nil,
      name: "apple", team_id: apple[:team_id], key_id: apple[:key_id], private_key: apple[:private_key]
  end

  # The login page, the mobile app's provider list and account linking all
  # read this list; "apple" matches the strategy's name and callback path.
  Rails.configuration.x.auth.sso_providers << { id: "apple", strategy: "apple", name: "apple" }
end

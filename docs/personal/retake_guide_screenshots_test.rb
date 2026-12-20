require "application_system_test_case"

# Retakes the onboarding guide's full-page screenshots with this
# installation's name and logo into GUIDE_OUT (docs/personal/guide-assets):
#   PRODUCT_NAME=Atlantis GUIDE_OUT=docs/personal/guide-assets \
#     bin/rails test docs/personal/retake_guide_screenshots_test.rb
class RetakeGuideScreenshotsTest < ApplicationSystemTestCase
  OUT = Pathname(ENV.fetch("GUIDE_OUT"))

  setup do
    Rails.configuration.stubs(:app_mode).returns("self_hosted".inquiry)
    ApplicationController.any_instance.stubs(:redis_connected?).returns(true)
    @previous_token = ENV["OPENAI_ACCESS_TOKEN"]
    ENV["OPENAI_ACCESS_TOKEN"] = "sk-guide-screenshot"
    family = Family.create!(name: "Doe Family", currency: "USD", locale: "en", country: "US", timezone: "America/New_York", date_format: "%m-%d-%Y")
    @user = family.users.create!(
      first_name: "John", last_name: "Doe", email: "john.doe@example.com",
      password: user_password_test, role: :admin, onboarded_at: 1.day.ago,
      ai_enabled: false, show_sidebar: true, show_ai_sidebar: true, theme: "light"
    )
    # The "What's new" popup would cover the page.
    @user.mark_release_seen!(Changelog.latest_tag) if Changelog.latest_tag
  end

  teardown do
    ENV["OPENAI_ACCESS_TOKEN"] = @previous_token
  end

  test "create account page" do
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-color-scheme", value: "light" } ])
    visit new_registration_path
    assert_selector "[data-password-visibility-target='hideIcon'].hidden", visible: :all
    shoot "guide-create-account.png"
  end

  test "empty dashboard" do
    sign_in @user
    visit root_path
    assert_text "John"
    shoot "guide-empty-dashboard.png"
  end

  test "dashboard with one account" do
    @user.update!(ai_enabled: true)
    Account.create_and_sync(
      {
        family: @user.family, name: "FLEECA Savings", balance: 1000, currency: "USD",
        accountable_type: "Depository", accountable_attributes: { subtype: "savings" }
      },
      opening_balance_date: Date.current
    )
    sign_in @user
    visit root_path
    first(:xpath, "//*[normalize-space(text())='Cash']").click
    assert_text "FLEECA Savings"
    shoot "guide-dashboard-one-account.png"
  end

  private
    def shoot(name)
      set_viewport(1280, 713)
      sleep 1.5
      page.save_screenshot(OUT.join(name).to_s)
    end

    # Resizes so the page itself (not the window) is 1280 x 713.
    def set_viewport(width, height)
      window = page.current_window
      window.resize_to(width, height)
      inner_w, inner_h = page.evaluate_script("[window.innerWidth, window.innerHeight]")
      window.resize_to(width + (width - inner_w), height + (height - inner_h))
    end
end

require "application_system_test_case"

class Settings::ExchangeRatesTest < ApplicationSystemTestCase
  setup do
    ExchangeRate.delete_all
    Rails.configuration.stubs(:app_mode).returns("self_hosted".inquiry)
    ApplicationController.any_instance.stubs(:redis_connected?).returns(true)
    users(:family_admin).update!(role: :super_admin)
    sign_in users(:family_admin)
  end

  test "adds a manual rate that then holds every day after it" do
    visit settings_exchange_rates_path
    click_on I18n.t("settings.exchange_rates.index.new"), match: :first

    within "dialog" do
      select "United States Dollar (USD)", from: "manual_exchange_rate[from_currency]"
      select "Turkmenistani Manat (TMT)", from: "manual_exchange_rate[to_currency]"
      fill_in "manual_exchange_rate[rate]", with: "19.8"
      fill_in "manual_exchange_rate[date]", with: 5.days.ago.to_date
      click_on I18n.t("settings.exchange_rates.form.create")
    end

    assert_text "1 USD = 19.8 TMT"
    assert_text I18n.t("settings.exchange_rates.pair_table.until_next_rate")
    assert_equal BigDecimal("19.8"), ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: Date.current).rate
  end
end

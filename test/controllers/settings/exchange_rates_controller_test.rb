require "test_helper"

class Settings::ExchangeRatesControllerTest < ActionDispatch::IntegrationTest
  setup do
    ExchangeRate.delete_all
    # The fixtures hold several families, so only a super admin manages the instance.
    users(:family_admin).update!(role: :super_admin)
    sign_in users(:family_admin)
    @rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 10.days.ago.to_date, rate: 19.8)
  end

  test "lists manual rates by pair" do
    with_self_hosting do
      get settings_exchange_rates_path
    end

    assert_response :success
    assert_select "h2, h3", text: "TMT / USD"
    assert_includes response.body, "1 USD = 19.8 TMT"
  end

  test "shows an empty state without manual rates" do
    @rate.destroy!

    with_self_hosting do
      get settings_exchange_rates_path
    end

    assert_response :success
    assert_includes response.body, I18n.t("settings.exchange_rates.index.empty_title")
  end

  test "renders the new and edit dialogs" do
    with_self_hosting do
      get new_settings_exchange_rate_path
      assert_response :success

      get edit_settings_exchange_rate_path(@rate)
      assert_response :success
    end
  end

  test "the new-rate dialog never opens on the same currency twice" do
    family = users(:family_admin).family
    family.update!(currency: "USD")
    family.accounts.update_all(currency: "USD")

    with_self_hosting do
      get new_settings_exchange_rate_path
    end

    assert_response :success
    assert_select "select[name='manual_exchange_rate[from_currency]'] option[selected][value='USD']"
    assert_select "select[name='manual_exchange_rate[to_currency]'] option[selected]", count: 0
    assert_select "select[name='manual_exchange_rate[to_currency]'] option[value='']", text: I18n.t("settings.exchange_rates.form.choose_currency")
  end

  test "the new-rate dialog defaults to a currency the family holds" do
    family = users(:family_admin).family
    family.update!(currency: "USD")
    family.accounts.first.update_columns(currency: "TMT")

    with_self_hosting do
      get new_settings_exchange_rate_path
    end

    assert_select "select[name='manual_exchange_rate[to_currency]'] option[selected][value='TMT']"
  end

  test "creates a manual rate and its daily rows" do
    with_self_hosting do
      assert_difference -> { ManualExchangeRate.count } do
        post settings_exchange_rates_path, params: { manual_exchange_rate: { from_currency: "USD", to_currency: "TMT", date: 2.days.ago.to_date, rate: "20.5" } }
      end
    end

    assert_redirected_to settings_exchange_rates_path
    assert_equal BigDecimal("20.5"), ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: Date.current).rate
  end

  test "re-renders the form with errors" do
    with_self_hosting do
      assert_no_difference -> { ManualExchangeRate.count } do
        post settings_exchange_rates_path, params: { manual_exchange_rate: { from_currency: "USD", to_currency: "USD", date: Date.current, rate: "0" } }
      end
    end

    assert_response :unprocessable_entity
  end

  test "updates a manual rate" do
    with_self_hosting do
      patch settings_exchange_rate_path(@rate), params: { manual_exchange_rate: { rate: "21.2" } }
    end

    assert_redirected_to settings_exchange_rates_path
    assert_equal BigDecimal("21.2"), @rate.reload.rate
    assert_equal BigDecimal("21.2"), ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: Date.current).rate
  end

  test "deletes a manual rate and its rows" do
    with_self_hosting do
      delete settings_exchange_rate_path(@rate)
    end

    assert_redirected_to settings_exchange_rates_path
    assert_not ManualExchangeRate.exists?(@rate.id)
    assert_not ExchangeRate.source_manual.exists?
  end

  test "is limited to users who manage the instance's settings" do
    [ users(:family_member), users(:empty) ].each do |user|
      assert user.admin? || user.member?
      sign_in user

      with_self_hosting do
        assert_not user.manages_instance_settings?

        get settings_exchange_rates_path
        assert_redirected_to accounts_path

        delete settings_exchange_rate_path(@rate)
      end
    end

    assert ManualExchangeRate.exists?(@rate.id)
  end

  test "with several real families a family admin can neither open nor change the rates" do
    Family.create!(name: "Second Family")
    admin = users(:family_admin)
    admin.update!(role: :admin)
    sign_in admin

    with_self_hosting do
      assert_not admin.manages_instance_settings?

      get settings_exchange_rates_path
      assert_redirected_to accounts_path

      assert_no_difference -> { ManualExchangeRate.count } do
        post settings_exchange_rates_path, params: { manual_exchange_rate: { from_currency: "USD", to_currency: "TMT", date: Date.current, rate: "99" } }
      end
      patch settings_exchange_rate_path(@rate), params: { manual_exchange_rate: { rate: "99" } }

      get settings_profile_path
      assert_response :success
      assert_not_includes response.body, settings_exchange_rates_path
    end

    assert_equal BigDecimal("19.8"), @rate.reload.rate
  end

  test "hides the settings nav item from users who don't manage the instance" do
    sign_in users(:empty)

    with_self_hosting do
      get settings_profile_path
    end

    assert_response :success
    assert_not_includes response.body, settings_exchange_rates_path
  end

  test "is unavailable on managed instances" do
    get settings_exchange_rates_path

    assert_response :forbidden
  end
end

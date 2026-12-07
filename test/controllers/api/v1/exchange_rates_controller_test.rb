# frozen_string_literal: true

require "test_helper"

class Api::V1::ExchangeRatesControllerTest < ActionDispatch::IntegrationTest
  setup do
    ExchangeRate.delete_all
    # The fixtures hold several families, so only a super admin manages the instance.
    @user = users(:family_admin)
    @user.update!(role: :super_admin)
    @user.api_keys.active.destroy_all

    @api_key = ApiKey.create!(
      user: @user,
      name: "Test Read-Write Key",
      scopes: [ "read_write" ],
      source: "web",
      display_key: "test_rw_#{SecureRandom.hex(8)}"
    )
    @read_only_api_key = ApiKey.create!(
      user: @user,
      name: "Test Read-Only Key",
      scopes: [ "read" ],
      source: "mobile",
      display_key: "test_ro_#{SecureRandom.hex(8)}"
    )
    Redis.new.del("api_rate_limit:#{@api_key.id}")
    Redis.new.del("api_rate_limit:#{@read_only_api_key.id}")

    @rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 30.days.ago.to_date, rate: 19.8)
    @later_rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 10.days.ago.to_date, rate: "20.5")
  end

  test "index requires authentication" do
    get api_v1_exchange_rates_url

    assert_response :unauthorized
  end

  test "index lists manual rates with the day each one ends" do
    get api_v1_exchange_rates_url, headers: api_headers(@read_only_api_key)

    assert_response :success
    body = JSON.parse(response.body)
    assert_equal [ @rate.id, @later_rate.id ], body["exchange_rates"].map { |rate| rate["id"] }

    first = body["exchange_rates"].first
    assert_equal "USD", first["from_currency"]
    assert_equal "TMT", first["to_currency"]
    assert_equal "19.8", first["rate"]
    assert_equal "0.050505050505", first["inverse_rate"]
    assert_equal 11.days.ago.to_date.iso8601, first["effective_until"]
    assert_nil body["exchange_rates"].last["effective_until"]
    assert_equal 2, body["pagination"]["total_count"]
  end

  test "index filters by currency and date" do
    ManualExchangeRate.create!(from_currency: "EUR", to_currency: "GBP", date: 5.days.ago.to_date, rate: 0.85)

    get api_v1_exchange_rates_url, params: { currency: "tmt", start_date: 15.days.ago.to_date.iso8601 }, headers: api_headers(@api_key)

    assert_response :success
    assert_equal [ @later_rate.id ], JSON.parse(response.body)["exchange_rates"].map { |rate| rate["id"] }
  end

  test "index rejects an invalid date filter" do
    get api_v1_exchange_rates_url, params: { start_date: "2026-13-01" }, headers: api_headers(@api_key)

    assert_response :unprocessable_entity
  end

  test "show returns a manual rate" do
    get api_v1_exchange_rate_url(@rate), headers: api_headers(@read_only_api_key)

    assert_response :success
    assert_equal @rate.id, JSON.parse(response.body)["id"]
  end

  test "show returns 404 for an unknown or malformed id" do
    get api_v1_exchange_rate_url(SecureRandom.uuid), headers: api_headers(@api_key)
    assert_response :not_found

    get api_v1_exchange_rate_url("nope"), headers: api_headers(@api_key)
    assert_response :not_found
  end

  test "create stores a manual rate and its daily rows" do
    with_self_hosting do
      assert_difference -> { ManualExchangeRate.count } do
        post api_v1_exchange_rates_url,
             params: { exchange_rate: { from_currency: "usd", to_currency: "TMT", date: 2.days.ago.to_date.iso8601, rate: "21.2" } },
             headers: api_headers(@api_key), as: :json
      end
    end

    assert_response :created
    body = JSON.parse(response.body)
    assert_equal "USD", body["from_currency"]
    assert_equal "21.2", body["rate"]
    assert_equal BigDecimal("21.2"), ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: Date.current).rate
  end

  test "create rejects invalid input" do
    with_self_hosting do
      post api_v1_exchange_rates_url,
           params: { exchange_rate: { from_currency: "USD", to_currency: "TMT", date: "2026-02-30", rate: "12abc" } },
           headers: api_headers(@api_key), as: :json
      assert_response :unprocessable_entity
      assert_equal [ "date must be a date in YYYY-MM-DD format", "rate must be a number" ], JSON.parse(response.body)["errors"]

      post api_v1_exchange_rates_url,
           params: { exchange_rate: { from_currency: "TMT", to_currency: "USD", date: @rate.date.iso8601, rate: "0.05" } },
           headers: api_headers(@api_key), as: :json
      assert_response :unprocessable_entity
      assert_equal "validation_failed", JSON.parse(response.body)["error"]
    end
  end

  test "create reports missing fields" do
    with_self_hosting do
      post api_v1_exchange_rates_url, params: { exchange_rate: { rate: "1" } }, headers: api_headers(@api_key), as: :json
    end

    assert_response :unprocessable_entity
    assert_includes JSON.parse(response.body)["errors"], "Date can't be blank"
  end

  test "update changes a manual rate" do
    with_self_hosting do
      patch api_v1_exchange_rate_url(@later_rate), params: { exchange_rate: { rate: "21" } }, headers: api_headers(@api_key), as: :json
    end

    assert_response :success
    assert_equal "21.0", JSON.parse(response.body)["rate"]
    assert_equal BigDecimal("21"), ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: Date.current).rate
  end

  test "destroy deletes a manual rate" do
    with_self_hosting do
      delete api_v1_exchange_rate_url(@later_rate), headers: api_headers(@api_key)
    end

    assert_response :no_content
    assert_not ManualExchangeRate.exists?(@later_rate.id)
    assert_equal BigDecimal("19.8"), ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: Date.current).rate
  end

  test "writes require the read_write scope" do
    with_self_hosting do
      delete api_v1_exchange_rate_url(@rate), headers: api_headers(@read_only_api_key)
    end

    assert_response :forbidden
    assert ManualExchangeRate.exists?(@rate.id)
  end

  test "writes are limited to self-hosted instances" do
    patch api_v1_exchange_rate_url(@rate), params: { exchange_rate: { rate: "1" } }, headers: api_headers(@api_key), as: :json

    assert_response :forbidden
    assert_equal "self_hosted_only", JSON.parse(response.body)["error"]
  end

  test "writes are limited to users who manage the instance's settings" do
    [ users(:family_member), users(:empty) ].each do |user|
      key = ApiKey.create!(user: user, name: "Other Key", scopes: [ "read_write" ], source: "web", display_key: "test_other_#{SecureRandom.hex(8)}")

      with_self_hosting do
        delete api_v1_exchange_rate_url(@rate), headers: api_headers(key)
      end

      assert_response :forbidden
      assert_equal "forbidden", JSON.parse(response.body)["error"]
    end

    assert ManualExchangeRate.exists?(@rate.id)
  end

  test "with several real families a family admin gets 403 from every write and can still read" do
    second_family = Family.create!(name: "Second Family")
    second_admin = second_family.users.create!(email: "second-admin@example.com", password: user_password_test, role: :admin)
    @user.update!(role: :admin)

    [ @user, second_admin ].each do |admin|
      assert_not admin.manages_instance_settings?
      key = ApiKey.create!(user: admin, name: "Admin Key", scopes: [ "read_write" ], source: "web", display_key: "test_admin_#{SecureRandom.hex(8)}")

      with_self_hosting do
        assert_no_difference -> { ManualExchangeRate.count } do
          post api_v1_exchange_rates_url,
               params: { exchange_rate: { from_currency: "USD", to_currency: "TMT", date: Date.current.iso8601, rate: "99" } },
               headers: api_headers(key), as: :json
          assert_response :forbidden
          assert_equal "forbidden", JSON.parse(response.body)["error"]

          patch api_v1_exchange_rate_url(@rate), params: { exchange_rate: { rate: "99" } }, headers: api_headers(key), as: :json
          assert_response :forbidden

          delete api_v1_exchange_rate_url(@rate), headers: api_headers(key)
          assert_response :forbidden
        end

        get api_v1_exchange_rates_url, headers: api_headers(key)
        assert_response :success
      end
    end

    assert_equal BigDecimal("19.8"), @rate.reload.rate
  end
end

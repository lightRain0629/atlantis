require "test_helper"
require "ostruct"

# A manual USD→TMT rate (ManualExchangeRate) against the provider paths and
# the figures that convert through it.
class ManualExchangeRateIntegrationTest < ActiveSupport::TestCase
  include ProviderTestHelper
  include BalanceTestHelper

  setup do
    ExchangeRate.delete_all
    @provider = mock("exchange rate provider")
    ExchangeRate.stubs(:provider).returns(@provider)
    @manual_from = 10.days.ago.to_date
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: @manual_from, rate: 19.8)
  end

  test "a provider import stops the day before the first manual rate" do
    start_date = 30.days.ago.to_date
    official = (start_date - ExchangeRate::Importer::PROVISIONAL_LOOKBACK_DAYS.days..Date.current).map do |date|
      OpenStruct.new(from: "USD", to: "TMT", date: date, rate: 3.5)
    end

    @provider.expects(:fetch_exchange_rates)
      .with(from: "USD", to: "TMT", start_date: start_date - ExchangeRate::Importer::PROVISIONAL_LOOKBACK_DAYS.days, end_date: @manual_from - 1.day)
      .returns(provider_success_response(official.select { |rate| rate.date < @manual_from }))

    ExchangeRate.import_provider_rates(from: "USD", to: "TMT", start_date: start_date, end_date: Date.current, clear_cache: true)

    assert_equal BigDecimal("3.5"), rate_on("USD", "TMT", @manual_from - 1.day).rate
    assert rate_on("USD", "TMT", @manual_from - 1.day).source_provider?
    assert_manual_from(@manual_from)
  end

  test "an import that only covers manual days does not call the provider" do
    @provider.expects(:fetch_exchange_rates).never

    assert_equal 0, ExchangeRate.import_provider_rates(from: "TMT", to: "USD", start_date: @manual_from, end_date: Date.current)
    assert_manual_from(@manual_from)
  end

  test "the importer never writes over manual rows, even when clearing its cache" do
    rates = (@manual_from - 5.days..Date.current).map { |date| OpenStruct.new(from: "USD", to: "TMT", date: date, rate: 3.5) }
    @provider.stubs(:fetch_exchange_rates).returns(provider_success_response(rates))

    ExchangeRate::Importer.new(
      exchange_rate_provider: @provider, provider_name: "twelve_data",
      from: "USD", to: "TMT", start_date: @manual_from, end_date: Date.current, clear_cache: true
    ).import_provider_rates

    assert_manual_from(@manual_from)
  end

  test "the importer's upsert keeps manual rows when it has not checked for them first" do
    importer = ExchangeRate::Importer.new(
      exchange_rate_provider: @provider, provider_name: "twelve_data",
      from: "USD", to: "TMT", start_date: @manual_from - 1.day, end_date: Date.current
    )
    # What a sync that read the table before the manual rate was saved would write.
    rows = (@manual_from - 1.day..Date.current).map { |date| { from_currency: "USD", to_currency: "TMT", date: date, rate: 3.5 } }

    assert_equal 1, importer.send(:upsert_rows, rows)
    assert_equal BigDecimal("3.5"), rate_on("USD", "TMT", @manual_from - 1.day).rate
    assert_manual_from(@manual_from)
  end

  test "rates_for finds the manual rate on its own, long after the stored days" do
    @provider.expects(:fetch_exchange_rate).never
    @provider.expects(:fetch_exchange_rates).never

    travel_to 90.days.from_now do
      assert_not ExchangeRate.exists?(date: Date.current - ExchangeRate::NEAREST_RATE_LOOKBACK_DAYS..)

      rates = ExchangeRate.rates_for([ "TMT", "USD" ], to: "USD", date: Date.current)

      assert_equal({ "USD" => 1, "TMT" => (BigDecimal("1") / BigDecimal("19.8")).round(12) }, rates)
      assert rate_on("TMT", "USD", Date.current).source_manual?
    end
  end

  test "a lookup uses the manual rate long after it was entered, without the provider" do
    @provider.expects(:fetch_exchange_rate).never

    travel_to 60.days.from_now do
      assert_equal BigDecimal("19.8"), ExchangeRate.find_or_fetch_rate(from: "USD", to: "TMT", date: Date.current).rate
      assert_equal Money.new(1980, "TMT"), Money.new(100, "USD").exchange_to("TMT", date: Date.current)
      # The inverse is stored to 12 decimal places, as provider inverses are.
      assert_equal BigDecimal("100"), Money.new(1980, "TMT").exchange_to("USD", date: Date.current).amount.round(2)
      assert_equal (BigDecimal("1") / BigDecimal("19.8")).round(12), ExchangeRate.rates_for([ "TMT" ], to: "USD", date: Date.current)["TMT"]
    end
  end

  test "a market data reset keeps manual rows" do
    @provider.stubs(:max_history_days).returns(nil)
    MarketDataResetJob.new.send(:delete_exchange_rates, [ { source: "USD", target: "TMT", start_date: 30.days.ago.to_date } ], end_date: Date.current)

    assert_manual_from(@manual_from)
  end

  test "the balance sheet and net worth convert at the manual rate, not the provider's" do
    ManualExchangeRate.destroy_all
    official = (30.days.ago.to_date..Date.current).flat_map do |date|
      [ { from_currency: "USD", to_currency: "TMT", date: date, rate: 3.5 },
        { from_currency: "TMT", to_currency: "USD", date: date, rate: (BigDecimal("1") / 3.5).round(12) } ]
    end
    ExchangeRate.upsert_all(official, unique_by: %i[from_currency to_currency date])
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: @manual_from, rate: 19.8)

    # A later sync that has the official rate for every day.
    @provider.stubs(:fetch_exchange_rates).returns(
      provider_success_response(official.select { |row| row[:from_currency] == "USD" }.map { |row| OpenStruct.new(from: "USD", to: "TMT", date: row[:date], rate: 3.5) })
    )
    ExchangeRate::Importer.new(
      exchange_rate_provider: @provider, provider_name: "twelve_data",
      from: "USD", to: "TMT", start_date: 30.days.ago.to_date, end_date: Date.current, clear_cache: true
    ).import_provider_rates
    assert_equal BigDecimal("3.5"), rate_on("USD", "TMT", @manual_from - 1.day).rate
    assert_manual_from(@manual_from)

    family = families(:empty)
    family.update!(currency: "USD")
    account = family.accounts.create!(name: "Manat cash", currency: "TMT", balance: 19_800, accountable: Depository.new)
    create_balance(account: account, date: 2.days.ago.to_date, balance: 19_800)
    create_balance(account: account, date: Date.current, balance: 19_800)

    balance_sheet = BalanceSheet.new(family)

    assert_equal 1000, balance_sheet.net_worth.round(2)
    assert_equal 1000, balance_sheet.assets.total.round(2)
    assert_equal 1000, balance_sheet.net_worth_series(period: Period.last_30_days).values.last.value.amount.round(2)
  end

  private
    def rate_on(from, to, date)
      ExchangeRate.find_by!(from_currency: from, to_currency: to, date: date)
    end

    def assert_manual_from(date)
      (date..Date.current).each do |day|
        forward = rate_on("USD", "TMT", day)
        assert_equal [ BigDecimal("19.8"), "manual" ], [ forward.rate, forward.source ], "USD/TMT on #{day}"
        assert rate_on("TMT", "USD", day).source_manual?, "TMT/USD on #{day}"
      end
    end
end

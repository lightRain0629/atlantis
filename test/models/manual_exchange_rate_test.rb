require "test_helper"

class ManualExchangeRateTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    ExchangeRate.delete_all
  end

  test "writes a row per day in both directions from its date through today" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 10.days.ago.to_date, rate: 19.8)

    forward = stored("USD", "TMT")
    inverse = stored("TMT", "USD")

    assert_equal (10.days.ago.to_date..Date.current).to_a, forward.map(&:date)
    assert forward.all? { |row| row.rate == BigDecimal("19.8") && row.source_manual? }
    assert_equal forward.map(&:date), inverse.map(&:date)
    assert inverse.all? { |row| row.rate == (BigDecimal("1") / BigDecimal("19.8")).round(12) && row.source_manual? }
  end

  test "a rate holds until the next manual rate of the pair, in either direction" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 20.days.ago.to_date, rate: 19.8)
    ManualExchangeRate.create!(from_currency: "TMT", to_currency: "USD", date: 5.days.ago.to_date, rate: BigDecimal("0.05"))

    rates = stored("USD", "TMT").to_h { |row| [ row.date, row.rate ] }

    assert_equal BigDecimal("19.8"), rates[20.days.ago.to_date]
    assert_equal BigDecimal("19.8"), rates[6.days.ago.to_date]
    assert_equal BigDecimal("20"), rates[5.days.ago.to_date]
    assert_equal BigDecimal("20"), rates[Date.current]
    assert_equal BigDecimal("0.05"), ExchangeRate.find_by!(from_currency: "TMT", to_currency: "USD", date: Date.current).rate
  end

  test "replaces provider rows from the first manual date on and keeps earlier ones" do
    ExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 5.days.ago.to_date, rate: 3.5)
    ExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 2.days.ago.to_date, rate: 3.5)
    ExchangeRate.create!(from_currency: "TMT", to_currency: "USD", date: Date.current + 3.days, rate: 0.2857)

    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 3.days.ago.to_date, rate: 19.8)

    assert_equal BigDecimal("3.5"), ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: 5.days.ago.to_date).rate
    assert ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: 5.days.ago.to_date).source_provider?
    assert_equal BigDecimal("19.8"), ExchangeRate.find_by!(from_currency: "USD", to_currency: "TMT", date: 2.days.ago.to_date).rate
    assert_not ExchangeRate.exists?(from_currency: "TMT", to_currency: "USD", date: Date.current + 3.days)
  end

  test "editing a rate rewrites its days and keeps the rows" do
    rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 3.days.ago.to_date, rate: 19.8)
    ids = stored("USD", "TMT").map(&:id)

    rate.update!(rate: 21.2)

    assert_equal ids, stored("USD", "TMT").map(&:id)
    assert stored("USD", "TMT").all? { |row| row.rate == BigDecimal("21.2") }
  end

  test "moving a rate later removes the days before it" do
    rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 10.days.ago.to_date, rate: 19.8)

    rate.update!(date: 4.days.ago.to_date)

    assert_equal 4.days.ago.to_date, stored("USD", "TMT").first.date
    assert_equal 4.days.ago.to_date, stored("TMT", "USD").first.date
  end

  test "deleting the last manual rate of a pair removes its rows and moves the cache version" do
    rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 3.days.ago.to_date, rate: 19.8)
    other = ExchangeRate.create!(from_currency: "EUR", to_currency: "TMT", date: 10.days.ago.to_date, rate: 4)
    other.update_columns(updated_at: 1.day.ago)
    version = ExchangeRate.where(to_currency: "TMT").updated_at_version

    travel 1.minute do
      rate.destroy!
    end

    assert_empty stored("USD", "TMT")
    assert_empty stored("TMT", "USD")
    assert_not_equal version, ExchangeRate.where(to_currency: "TMT").updated_at_version
  end

  test "deleting a rate between two others carries the earlier one over its days" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 10.days.ago.to_date, rate: 19.8)
    middle = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 6.days.ago.to_date, rate: 20.5)
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 2.days.ago.to_date, rate: 21)

    middle.destroy!

    rates = stored("USD", "TMT").to_h { |row| [ row.date, row.rate ] }
    assert_equal BigDecimal("19.8"), rates[6.days.ago.to_date]
    assert_equal BigDecimal("19.8"), rates[3.days.ago.to_date]
    assert_equal BigDecimal("21"), rates[2.days.ago.to_date]
  end

  test "changing the pair rewrites both pairs" do
    rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 3.days.ago.to_date, rate: 19.8)

    rate.update!(from_currency: "EUR", rate: 21)

    assert_empty stored("USD", "TMT")
    assert_equal 4, stored("EUR", "TMT").count
  end

  test "carries the latest rate forward to a later day" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 3.days.ago.to_date, rate: 19.8)

    travel_to 40.days.from_now do
      assert_equal 3.days.ago.to_date - 40.days, ManualExchangeRate.carry_forward(from: "TMT", to: "USD")
      assert_equal Date.current, stored("USD", "TMT").last.date
      assert_equal Date.current, stored("TMT", "USD").last.date
    end
  end

  test "stored_rate returns nothing before the pair's first manual date" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 3.days.ago.to_date, rate: 19.8)

    assert_nil ManualExchangeRate.stored_rate(from: "USD", to: "TMT", date: 4.days.ago.to_date)
    assert_equal BigDecimal("19.8"), ManualExchangeRate.stored_rate(from: "USD", to: "TMT", date: Date.current + 30.days).rate
  end

  test "validates currencies, rate and date" do
    rate = ManualExchangeRate.new(from_currency: "usd", to_currency: "USD", date: Date.current, rate: 0)
    assert_not rate.valid?
    assert_equal "USD", rate.from_currency
    assert rate.errors.added?(:to_currency, :same_as_from_currency)
    assert rate.errors.of_kind?(:rate, :greater_than)

    rate = ManualExchangeRate.new(from_currency: "XXX1", to_currency: "TMT", date: Date.current + 2.years, rate: 19.8)
    assert_not rate.valid?
    assert rate.errors.of_kind?(:from_currency, :inclusion)
    assert rate.errors.of_kind?(:date, :too_late)

    rate = ManualExchangeRate.new(from_currency: "USD", to_currency: "TMT", date: Date.new(1999, 12, 31), rate: 19.8)
    assert_not rate.valid?
    assert_includes rate.errors[:date], "must be on or after #{I18n.l(Date.new(2000, 1, 1))}"
    assert ManualExchangeRate.new(from_currency: "USD", to_currency: "TMT", date: Date.new(2000, 1, 1), rate: 19.8).valid?
  end

  test "allows one manual rate per pair and day, in either direction" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: Date.current, rate: 19.8)

    duplicate = ManualExchangeRate.new(from_currency: "TMT", to_currency: "USD", date: Date.current, rate: 0.05)
    assert_not duplicate.valid?
    assert duplicate.errors.of_kind?(:date, :taken)
  end

  test "queues a refresh of affected accounts from the earliest changed day" do
    rate = nil
    assert_enqueued_with(job: ManualExchangeRateRefreshJob, args: [ "USD", "TMT", 3.days.ago.to_date ]) do
      rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 3.days.ago.to_date, rate: 19.8)
    end

    assert_enqueued_with(job: ManualExchangeRateRefreshJob, args: [ "USD", "TMT", 8.days.ago.to_date ]) do
      rate.update!(date: 8.days.ago.to_date)
    end
  end

  test "the save re-checks the day under the pair's lock" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: Date.current, rate: 19.8)
    locks = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      locks << payload[:sql] if payload[:sql].include?("pg_advisory_xact_lock")
    end

    # As if a concurrent save of the inverse passed validation before this one committed.
    duplicate = ManualExchangeRate.new(from_currency: "TMT", to_currency: "USD", date: Date.current, rate: 0.05)
    assert_not duplicate.save(validate: false)

    assert duplicate.errors.of_kind?(:date, :taken)
    assert_equal 1, ManualExchangeRate.count
    assert_equal [ "manual_exchange_rates:TMT:USD" ], locks.map { |sql| sql[/manual_exchange_rates:[A-Z]+:[A-Z]+/] }
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  test "a rate long before its pair's others is written by a job, and read from the rate until then" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 10.days.ago.to_date, rate: 19.8)
    old_from = Date.new(2020, 1, 1)

    assert_enqueued_with(job: ManualExchangeRateMaterializeJob, args: [ "USD", "TMT", old_from, 11.days.ago.to_date, old_from ]) do
      assert_no_enqueued_jobs(only: ManualExchangeRateRefreshJob) do
        ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: old_from, rate: 3.5)
      end
    end

    assert_not ExchangeRate.exists?(date: ..11.days.ago.to_date)
    assert_equal BigDecimal("19.8"), stored("USD", "TMT").first.rate
    pending = ManualExchangeRate.stored_rate(from: "TMT", to: "USD", date: Date.new(2023, 6, 1))
    assert pending.new_record?
    assert_equal [ old_from, (BigDecimal("1") / BigDecimal("3.5")).round(12) ], [ pending.date, pending.rate ]

    assert_enqueued_with(job: ManualExchangeRateRefreshJob, args: [ "USD", "TMT", old_from ]) do
      perform_enqueued_jobs(only: ManualExchangeRateMaterializeJob)
    end

    rows = stored("USD", "TMT")
    assert_equal (old_from..Date.current).to_a, rows.map(&:date)
    assert_equal [ BigDecimal("3.5"), BigDecimal("19.8") ], rows.map(&:rate).uniq
    assert ManualExchangeRate.stored_rate(from: "TMT", to: "USD", date: Date.new(2023, 6, 1)).persisted?
  end

  test "editing an old rate rewrites only the days it governs" do
    old = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 30.days.ago.to_date, rate: 19.8)
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 10.days.ago.to_date, rate: 20.5)
    later_ids = stored("USD", "TMT").select { |row| row.date >= 10.days.ago.to_date }.to_h { |row| [ row.id, row.updated_at ] }

    travel 1.minute do
      old.update!(rate: 19)
    end

    rows = stored("USD", "TMT")
    assert rows.select { |row| row.date < 10.days.ago.to_date }.all? { |row| row.rate == BigDecimal("19") }
    assert_equal later_ids, rows.select { |row| row.date >= 10.days.ago.to_date }.to_h { |row| [ row.id, row.updated_at ] }
  end

  test "a long gap is carried forward by a job" do
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: Date.current, rate: 19.8)

    travel_to 2.years.from_now do
      assert_enqueued_with(job: ManualExchangeRateMaterializeJob) do
        rate = ManualExchangeRate.stored_rate(from: "USD", to: "TMT", date: Date.current)
        assert_equal BigDecimal("19.8"), rate.rate
      end
      assert_not ExchangeRate.exists?(date: Date.current)

      perform_enqueued_jobs(only: ManualExchangeRateMaterializeJob)
      assert_equal BigDecimal("19.8"), stored("USD", "TMT").last.rate
      assert_equal Date.current, stored("TMT", "USD").last.date
    end
  end

  private
    def stored(from, to)
      ExchangeRate.where(from_currency: from, to_currency: to).order(:date).to_a
    end
end

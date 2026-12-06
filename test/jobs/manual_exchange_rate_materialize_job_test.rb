require "test_helper"

class ManualExchangeRateMaterializeJobTest < ActiveJob::TestCase
  setup do
    ExchangeRate.delete_all
    @rate = ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: 10.days.ago.to_date, rate: 19.8)
    ExchangeRate.source_manual.delete_all
  end

  test "writes the span within the pair's manual range, then queues the refresh" do
    assert_enqueued_with(job: ManualExchangeRateRefreshJob, args: [ "TMT", "USD", 20.days.ago.to_date ]) do
      ManualExchangeRateMaterializeJob.perform_now("TMT", "USD", 20.days.ago.to_date, 5.days.from_now.to_date, 20.days.ago.to_date)
    end

    assert_equal (10.days.ago.to_date..Date.current).to_a, ExchangeRate.where(from_currency: "TMT", to_currency: "USD").order(:date).pluck(:date)
    assert ExchangeRate.where(from_currency: "USD", to_currency: "TMT").all? { |row| row.rate == BigDecimal("19.8") && row.source_manual? }
  end

  test "enqueue_once queues a span once" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    dates = 10.days.ago.to_date..Date.current

    assert_enqueued_jobs 1, only: ManualExchangeRateMaterializeJob do
      ManualExchangeRateMaterializeJob.enqueue_once("USD", "TMT", dates)
      ManualExchangeRateMaterializeJob.enqueue_once("TMT", "USD", dates)
    end
  end
end

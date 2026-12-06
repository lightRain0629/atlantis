require "test_helper"

class ManualExchangeRateRefreshJobTest < ActiveJob::TestCase
  setup do
    @family = families(:empty)
    @family.update!(currency: "USD")
    @start_date = 5.days.ago.to_date
  end

  test "syncs accounts in the pair that convert from its other currency" do
    manat = @family.accounts.create!(name: "Manat cash", currency: "TMT", balance: 100, accountable: Depository.new)
    dollar_with_manat_entry = @family.accounts.create!(name: "Dollars", currency: "USD", balance: 100, accountable: Depository.new)
    dollar_with_manat_entry.entries.create!(name: "Lunch", date: 2.days.ago.to_date, amount: 50, currency: "TMT", entryable: Transaction.new)
    unrelated = @family.accounts.create!(name: "Euros", currency: "EUR", balance: 100, accountable: Depository.new)
    plain_dollar = @family.accounts.create!(name: "Plain dollars", currency: "USD", balance: 100, accountable: Depository.new)

    ManualExchangeRateRefreshJob.perform_now("USD", "TMT", @start_date)

    assert_equal @start_date, manat.syncs.last&.window_start_date
    assert_equal @start_date, dollar_with_manat_entry.syncs.last&.window_start_date
    assert_empty unrelated.syncs
    assert_empty plain_dollar.syncs
  end

  test "asks a running sync for a full resync instead of queueing another" do
    manat = @family.accounts.create!(name: "Manat cash", currency: "TMT", balance: 100, accountable: Depository.new)
    running = manat.syncs.create!(status: "syncing")

    assert_no_difference -> { manat.syncs.count } do
      ManualExchangeRateRefreshJob.perform_now("USD", "TMT", @start_date)
    end
    assert running.reload.full_resync_requested?
  end
end

require "test_helper"
require Rails.root.join("test/support/capture_test_helper").to_s

# A TMT family whose table rate for USD is the manual 19.8, with entries
# whose real rate was 20. Each report must count them at 20.
class Transaction::StoredRateTest < ActiveSupport::TestCase
  include CaptureTestHelper

  setup do
    @family = Family.create!(name: "Rates", currency: "TMT", timezone: "UTC")
    @cash = @family.accounts.create!(name: "Cash", currency: "TMT", balance: 0, accountable: Depository.new)
    @card = @family.accounts.create!(name: "Card", currency: "USD", balance: 0, accountable: Depository.new)
    @date = Date.current.beginning_of_month
    store_rates("USD" => { "TMT" => 19.8 }, "TMT" => { "USD" => 0.050505050505 })
  end

  test "the income statement counts a foreign expense at its own rate" do
    expense(@cash, 10, "USD", rate: 20)  # 200 TMT
    expense(@cash, 5, "USD")             # 99 TMT at the table rate

    assert_equal 299, expense_total
  end

  test "an entry already in the family currency counts as it is, whatever its rate" do
    expense(@card, 200, "TMT", rate: 0.0505)

    assert_equal 200, expense_total
  end

  test "an account in another currency than the family's converts at the table from there" do
    @family.update!(currency: "EUR")
    store_rates("TMT" => { "EUR" => 0.05 }, "USD" => { "EUR" => 0.9 })
    expense(@cash, 10, "USD", rate: 20)

    assert_equal 10, expense_total # 10 × 20 TMT × 0.05, not 10 × 0.9
  end

  test "with no rate from the account's currency the entry falls back to the table rate from its own" do
    @family.update!(currency: "EUR")
    store_rates("USD" => { "EUR" => 0.9 })
    expense(@cash, 10, "USD", rate: 20)

    assert_equal 9, expense_total
  end

  test "with the account already in the report currency the stored rate needs no lookup" do
    entry = expense(@cash, 10, "USD", rate: 20)
    no_lookup = ->(*) { flunk "no rate lookup expected" }

    assert_equal 200, Transaction::StoredRate.convert(entry, entry.amount, to: "TMT", rate_lookup: no_lookup)
  end

  test "only a positive number or a plain decimal string counts as a rate" do
    entry = expense(@cash, 10, "USD", rate: 20)

    { "20" => 200, " 20.5 " => 205, -20 => 198, 0 => 198, "abc" => 198, "1e3" => 198, [ 20 ] => 198 }.each do |value, expected|
      entry.transaction.update_column(:extra, { "exchange_rate" => value })
      assert_equal expected, expense_total, "rate #{value.inspect}"
      assert_equal expected, report_amount(entry.reload), "reports rate #{value.inspect}"
    end
  end

  test "splitting an entry keeps its rate on every part" do
    entry = expense(@cash, 10, "USD", rate: 20)

    parts = entry.split!([ { name: "A", amount: 6, category_id: nil }, { name: "B", amount: 4, category_id: nil } ])

    assert_equal [ 20, 20 ], parts.map { |part| Transaction::StoredRate.rate_for(part.transaction) }
    assert_equal 200, expense_total
    assert_equal [ 120, 80 ], parts.map { |part| report_amount(part.reload) }
  end

  test "the cash flow and its daily series use the rate" do
    expense(@cash, 10, "USD", rate: 20)

    cash_flow = IncomeStatement::CashFlow.new(@family.income_statement(user: nil), month: @date, as_of: @date).as_json

    assert_equal "200.0", cash_flow[:spending]
    assert_equal "200.0", cash_flow[:spending_comparison][:current].last[:amount]
  end

  test "the transactions summary uses the rate" do
    expense(@cash, 10, "USD", rate: 20)
    income(@cash, 50, "USD", rate: 20)

    totals = Transaction::Search.new(@family).totals

    assert_equal Money.new(200, "TMT"), totals.expense_money
    assert_equal Money.new(1000, "TMT"), totals.income_money
  end

  test "the reports page breakdown uses the rate" do
    entry = expense(@cash, 10, "USD", rate: 20)
    plain = expense(@cash, 5, "USD")
    native = expense(@card, 200, "TMT", rate: 0.0505)

    assert_equal [ 200, 99, 200 ], [ entry, plain, native ].map { |e| report_amount(e) }
  end

  test "family stats and category stats use the rate" do
    expense(@cash, 10, "USD", rate: 20, date: @date.prev_month)
    statement = @family.income_statement(user: nil)

    assert_equal 200, statement.median_expense(interval: "month")
    assert_equal 200, statement.median_expense(interval: "month", category: nil)
  end

  test "balances and net worth use the rate" do
    @cash.entries.create!(name: "Opening", date: @date - 1.day, amount: 1000, currency: "TMT", entryable: Valuation.new(kind: "opening_anchor"))
    expense(@cash, 10, "USD", rate: 20)

    Balance::Materializer.new(@cash.reload, strategy: :forward).materialize_balances

    assert_equal 800, @cash.reload.balance
    assert_equal 800, @family.balance_sheet(user: nil).net_worth
  end

  test "a transfer's custom rate is stored in the destination's currency, so reports need no lookup" do
    transfer = Transfer::Creator.new(
      family: @family, source_account_id: @card.id, destination_account_id: @cash.id,
      date: @date, amount: 10, exchange_rate: 20
    ).create

    assert_equal [ -200, "TMT" ], [ transfer.inflow_transaction.entry.amount, transfer.inflow_transaction.entry.currency ]
    assert_equal Money.new(200, "TMT"), Transaction::Search.new(@family).totals.transfer_inflow_money
  end

  test "a capture's rate is the transaction's rate, in the same direction" do
    user = @family.users.create!(email: "rates@example.com", password: user_password_test, role: "admin", first_name: "R", last_name: "T")
    @cash.update!(owner: user)
    capture = create_capture(user: user, operations: [ expense_operation(account: @cash, currency: "USD", amount: "10", rate: "20") ])

    capture.confirm!

    entry = Entry.find(capture.entry_ids.first)
    assert_equal 20, Transaction::StoredRate.rate_for(entry.transaction)
    assert_equal 200, expense_total
  end

  private
    def store_rates(table)
      rows = table.flat_map do |from, tos|
        tos.map { |to, rate| { from_currency: from, to_currency: to, date: @date - 1.month, rate: rate } }
      end
      ExchangeRate.upsert_all(rows, unique_by: %i[from_currency to_currency date])
    end

    def expense(account, amount, currency, rate: nil, date: @date)
      account.entries.create!(
        name: "Expense", date: date, amount: amount, currency: currency,
        entryable: Transaction.new(exchange_rate: rate)
      )
    end

    def income(account, amount, currency, rate: nil)
      expense(account, -amount, currency, rate: rate)
    end

    def expense_total
      Rails.cache.clear
      @family.reload.income_statement(user: nil).totals(date_range: @date..@date.end_of_month).expense_money.amount
    end

    def report_amount(entry)
      ReportsController.new.send(:report_amount_converter, @family.reload.currency).call(entry)
    end
end

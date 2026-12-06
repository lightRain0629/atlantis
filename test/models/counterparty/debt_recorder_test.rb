require "test_helper"

class Counterparty::DebtRecorderTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @cash = accounts(:depository) # USD
    @batyr = counterparties(:batyr)
    @recorder = Counterparty::DebtRecorder.new(family: @family)
  end

  test "borrow moves money from the person's Loan account into mine" do
    entries = record(kind: "borrow", amount: "120")

    loan = @batyr.payable_account("USD")
    assert loan.loan?
    assert_equal @family, loan.family
    assert_equal @cash.owner, loan.owner
    assert_equal [ loan, @cash ], entries.map(&:account)
    assert_equal [ 120, -120 ], entries.map(&:amount)
    assert_equal 120, materialized_balance(loan)
  end

  test "lend moves money into the person's receivable account" do
    entries = record(kind: "lend", amount: "50")

    receivable = @batyr.receivable_account("USD")
    assert receivable.other_asset?
    assert_equal [ @cash, receivable ], entries.map(&:account)
    assert_equal 50, materialized_balance(receivable)
  end

  test "repay and collect reduce what is owed" do
    record(kind: "borrow", amount: "100", date: 3.days.ago.to_date)
    record(kind: "repay_debt", amount: "30", date: 2.days.ago.to_date)
    record(kind: "lend", amount: "80", date: 3.days.ago.to_date)
    record(kind: "collect_debt", amount: "20", date: 1.day.ago.to_date)

    assert_equal 70, materialized_balance(@batyr.payable_account("USD"))
    assert_equal 60, materialized_balance(@batyr.receivable_account("USD"))
    assert_equal 1, @batyr.accounts.where(accountable_type: "Loan").count
    assert_equal 1, @batyr.accounts.where(accountable_type: "OtherAsset").count
  end

  test "repaying a person is not a budgeted loan payment" do
    record(kind: "borrow", amount: "100")
    entries = record(kind: "repay_debt", amount: "40")

    outflow = entries.first.entryable
    assert_equal "cc_payment", outflow.kind
    assert_includes Transaction::BUDGET_EXCLUDED_KINDS, outflow.kind
  end

  test "keeps one debt account per currency" do
    @family.update!(currency: "USD")
    ExchangeRate.create!(from_currency: "TMT", to_currency: "USD", date: Date.current, rate: 0.05)

    record(kind: "borrow", amount: "10", currency: "USD")
    record(kind: "borrow", amount: "200", currency: "TMT", rate: "0.05")

    assert_equal %w[TMT USD], @batyr.accounts.order(:currency).pluck(:currency)
  end

  test "converts when the account holds another currency" do
    # Borrowed 200 TMT, received as USD at 0.05.
    entries = record(kind: "borrow", amount: "200", currency: "TMT", rate: "0.05")
    assert_equal "TMT", entries.first.currency
    assert_equal 200, entries.first.amount
    assert_equal(-10, entries.last.amount)

    # Lent 100 TMT, paid out of USD: 5 USD leaves, the person owes 100 TMT.
    entries = record(kind: "lend", amount: "100", currency: "TMT", rate: "0.05")
    assert_equal 5, entries.first.amount
    assert_equal "USD", entries.first.currency
    assert_equal(-100, entries.last.amount)
    assert_equal "TMT", entries.last.currency
  end

  test "uses the rate table when no rate is given" do
    ExchangeRate.create!(from_currency: "TMT", to_currency: "USD", date: Date.current, rate: 0.05)

    entries = record(kind: "lend", amount: "100", currency: "TMT")

    assert_equal 5, entries.first.amount
    assert_equal(-100, entries.last.amount)
  end

  test "finds a person by alias, case-insensitively" do
    entries = record(counterparty: { name: "батыр" }, kind: "lend", amount: "5")

    assert_equal @batyr, entries.last.account.counterparty
  end

  test "creates a person by name when missing" do
    assert_difference -> { @family.counterparties.count }, 1 do
      record(counterparty: { name: "  Merdan  " }, kind: "lend", amount: "5")
    end
    assert_equal 1, @family.counterparties.find_by!(name: "Merdan").accounts.count
  end

  test "is idempotent per key, including across currencies" do
    first = record(kind: "lend", amount: "100", currency: "TMT", rate: "0.05", idempotency_key: "capture:1:0")

    assert_no_difference -> { Entry.count } do
      again = record(kind: "lend", amount: "100", currency: "TMT", rate: "0.05", idempotency_key: "capture:1:0")
      assert_equal first.map(&:id), again.map(&:id)
    end
  end

  test "reusing a key for a different request raises IdempotencyMismatch" do
    record(kind: "lend", amount: "100", idempotency_key: "capture:2:0")

    [
      { kind: "lend", amount: "101" },
      { kind: "lend", amount: "100", date: 1.day.ago.to_date },
      { kind: "borrow", amount: "100" },
      { kind: "lend", amount: "100", counterparty: counterparties(:arslan) },
      { kind: "lend", amount: "100", currency: "TMT", rate: "0.05" }
    ].each do |changed|
      assert_no_difference -> { Entry.count }, changed.inspect do
        error = assert_raises(Counterparty::DebtRecorder::IdempotencyMismatch, changed.inspect) do
          record(**changed, idempotency_key: "capture:2:0")
        end
        assert_kind_of Counterparty::DebtRecorder::Error, error
      end
    end
  end

  test "a cross-currency retry with a different rate is a mismatch" do
    record(kind: "borrow", amount: "200", currency: "TMT", rate: "0.05", idempotency_key: "capture:3:0")

    assert_raises(Counterparty::DebtRecorder::IdempotencyMismatch) do
      record(kind: "borrow", amount: "200", currency: "TMT", rate: "0.06", idempotency_key: "capture:3:0")
    end
  end

  test "a new name created concurrently is re-read, not a crash" do
    merdan = @family.counterparties.create!(name: "Merdan")
    # Both lookups miss, as for two first-time calls racing each other.
    Counterparty.stubs(:matching).returns(Counterparty.none).then.returns(Counterparty.where(id: merdan.id))

    entries = record(counterparty: { name: "Merdan" }, kind: "lend", amount: "5")

    assert_equal merdan, entries.last.account.counterparty
  end

  test "the unique index backs up the name check" do
    merdan = @family.counterparties.create!(name: "Merdan")
    Counterparty.stubs(:matching).returns(Counterparty.none).then.returns(Counterparty.where(id: merdan.id))
    Counterparty.any_instance.stubs(:valid?).returns(true)

    entries = record(counterparty: { name: "merdan" }, kind: "lend", amount: "5")

    assert_equal merdan, entries.last.account.counterparty
  end

  test "errors are translated" do
    I18n.with_locale(:ru) do
      error = assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "lend", amount: "0") }
      assert_equal "Сумма: должно быть больше 0.", error.message
    end
    error = assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "gift") }
    assert_equal "gift isn't a kind of debt record.", error.message
  end

  test "stores notes on both legs" do
    entries = record(kind: "borrow", amount: "10", notes: "for the car")

    assert_equal [ "for the car" ] * 2, entries.map { |e| e.reload.notes }
  end

  test "moves the opening anchor back for an older debt" do
    record(kind: "lend", amount: "10", date: Date.current)
    receivable = @batyr.receivable_account("USD")
    old_date = receivable.opening_anchor_date - 10.days

    record(kind: "lend", amount: "15", date: old_date)

    receivable = Account.find(receivable.id)
    assert_equal old_date.prev_day, receivable.opening_anchor_date
    assert_equal 25, materialized_balance(receivable)
  end

  test "rejects bad input" do
    assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "gift", amount: "1") }
    assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "lend", amount: "0") }
    assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "lend", amount: "abc") }
    assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "lend", amount: "1", currency: "XXZ") }
    assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "lend", amount: "1", account: accounts(:other_asset).tap { |a| a.update_column(:counterparty_id, @batyr.id) }) }

    other_family_account = families(:empty).accounts.create!(name: "Theirs", balance: 0, currency: "USD", accountable: Depository.new)
    assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "lend", amount: "1", account: other_family_account) }
  end

  test "rejects a person from another family" do
    stranger = families(:empty).counterparties.create!(name: "Stranger")

    assert_raises(Counterparty::DebtRecorder::Error) { record(kind: "lend", amount: "1", counterparty: stranger) }
    assert_raises(ActiveRecord::RecordNotFound) { record(kind: "lend", amount: "1", counterparty: { id: stranger.id, name: "Stranger" }) }
  end

  private
    def record(**overrides)
      @recorder.call(**{ kind: "borrow", account: @cash, counterparty: @batyr, amount: "1", currency: "USD", date: Date.current }.merge(overrides))
    end

    def materialized_balance(account)
      Balance::Materializer.new(account.reload, strategy: :forward).materialize_balances
      account.reload.balance
    end
end

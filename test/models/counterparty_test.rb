require "test_helper"

class CounterpartyTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @cash = accounts(:depository)
    @batyr = counterparties(:batyr)
    @recorder = Counterparty::DebtRecorder.new(family: @family)
  end

  test "names are unique per family, ignoring case" do
    duplicate = @family.counterparties.build(name: "batyr")

    assert_not duplicate.valid?
    assert families(:empty).counterparties.build(name: "Batyr").valid?
  end

  test "matches by name or alias" do
    assert_equal [ @batyr ], @family.counterparties.matching(" BATYR ").to_a
    assert_equal [ @batyr ], @family.counterparties.matching("batyr aga").to_a
    assert_empty @family.counterparties.matching("Bat")
    assert_equal [ @batyr ], @family.counterparties.search("bat").to_a
  end

  test "reads aliases from comma or line separated text" do
    @batyr.update!(aliases_text: "Батыр,  Batyr aga\nBatya, Batya")

    assert_equal [ "Батыр", "Batyr aga", "Batya" ], @batyr.aliases
  end

  test "balances net both sides per currency" do
    usd_loan = debt_account("Loan", "USD", 70)
    debt_account("OtherAsset", "USD", 100)
    debt_account("Loan", "TMT", 500)

    balances = @batyr.balances

    assert_equal %w[TMT USD], balances.map(&:currency)
    assert_equal Money.new(-500, "TMT"), balances.first.net
    assert_equal Money.new(30, "USD"), balances.last.net

    visible = Account.where.not(id: usd_loan.id)
    assert_equal Money.new(100, "USD"), @batyr.balances(accounts: visible).find { |b| b.currency == "USD" }.net
  end

  test "can't be deleted while it has debt accounts" do
    debt_account("Loan", "USD", 0)

    assert_not @batyr.destroy
    assert counterparties(:arslan).destroy
  end

  test "settle nets both sides, then collects the rest into cash" do
    record("lend", 100)
    record("borrow", 30)
    receivable = @batyr.receivable_account("USD")
    payable = @batyr.payable_account("USD")

    entries = @batyr.settle!(currency: "USD", account: @cash)

    offset, collection = entries.each_slice(2).to_a
    assert_equal [ receivable, payable ], offset.map(&:account)
    assert_equal [ 30, -30 ], offset.map(&:amount)
    assert_equal [ receivable, @cash ], collection.map(&:account)
    assert_equal [ 70, -70 ], collection.map(&:amount)
    assert_equal [ 0, 0 ], [ receivable, payable ].map { |account| Counterparty.current_balance(account) }
  end

  test "settle works straight after recording, before any sync" do
    record("lend", 100)
    assert_equal 0, @batyr.receivable_account("USD").balance

    entries = @batyr.settle!(currency: "USD", account: @cash)

    assert_equal [ 100, -100 ], entries.map(&:amount)
  end

  test "settle repays what I owe, up to the amount given" do
    record("borrow", 80)
    payable = @batyr.payable_account("USD")

    entries = @batyr.settle!(currency: "USD", account: @cash, amount: "50")

    assert_equal [ @cash, payable ], entries.map(&:account)
    assert_equal [ 50, -50 ], entries.map(&:amount)
  end

  test "a partial settlement only moves cash, without netting" do
    record("lend", 100)
    record("borrow", 30)

    entries = @batyr.settle!(currency: "USD", account: @cash, amount: "20")

    assert_equal [ @batyr.receivable_account("USD"), @cash ], entries.map(&:account)
    assert_equal Money.new(50, "USD"), @batyr.current_balance_for("USD").net
  end

  test "settling when both owe the same nets them, with no cash" do
    record("lend", 40)
    record("borrow", 40)

    entries = @batyr.settle!(currency: "USD", account: @cash)

    assert_equal [ @batyr.receivable_account("USD"), @batyr.payable_account("USD") ], entries.map(&:account)
  end

  test "settle won't go past what is outstanding" do
    record("lend", 100)

    error = assert_raises(Counterparty::DebtRecorder::Error) { @batyr.settle!(currency: "USD", account: @cash, amount: "300") }
    assert_equal "The amount can't be more than what's outstanding ($100.00).", error.message
    assert_raises(Counterparty::DebtRecorder::Error) { @batyr.settle!(currency: "USD", account: @cash, amount: "-5") }
    assert_equal 100, Counterparty.current_balance(@batyr.receivable_account("USD"))
  end

  test "settling again with the same key returns the first settlement" do
    record("lend", 100)
    record("borrow", 30)
    first = @batyr.settle!(currency: "USD", account: @cash, idempotency_key: "settle-1")

    assert_no_difference -> { Entry.count } do
      again = @batyr.settle!(currency: "USD", account: @cash, idempotency_key: "settle-1")
      assert_equal first.map(&:id), again.map(&:id)
    end
  end

  test "settle refuses when nothing is owed, in the user's language" do
    assert_raises(Counterparty::DebtRecorder::Error) { @batyr.settle!(currency: "USD", account: @cash) }

    I18n.with_locale(:ru) do
      error = assert_raises(Counterparty::DebtRecorder::Error) { @batyr.settle!(currency: "USD", account: @cash) }
      assert_equal "В USD никто никому не должен.", error.message
    end
  end

  test "renaming a person renames the accounts that still carry the old name" do
    record("lend", 10)
    record("borrow", 10)
    payable = @batyr.payable_account("USD")
    payable.update!(name: "Batyr's car loan")

    @batyr.update!(name: "Batyr B.")

    assert_equal "Batyr B. · owes me (USD)", @batyr.receivable_account("USD").name
    assert_equal "Batyr's car loan", payable.reload.name
  end

  test "synced balances sum every account, even with equal balances, through a DISTINCT scope" do
    debt_account("OtherAsset", "USD", 25)
    debt_account("OtherAsset", "USD", 25)

    balances = Counterparty.balances_by_counterparty(Account.accessible_by(users(:family_admin)))

    assert_equal Money.new(50, "USD"), balances.fetch(@batyr.id).first.owed_to_me
  end

  test "a person's receivable moves with transactions; other assets keep valuation-only balances" do
    @recorder.call(kind: "lend", account: @cash, counterparty: @batyr, amount: 40, currency: "USD", date: 2.days.ago.to_date)
    receivable = @batyr.receivable_account("USD")

    plain = Account.create_and_sync({ family: @family, name: "Painting", balance: 0, currency: "USD", accountable_type: "OtherAsset" }, skip_initial_sync: true)
    Transfer::Creator.new(family: @family, source_account_id: @cash.id, destination_account_id: plain.id, date: 2.days.ago.to_date, amount: 40).create

    [ receivable, plain ].each { |account| Balance::Materializer.new(account.reload, strategy: :forward).materialize_balances }

    assert_equal 40, receivable.reload.balance
    assert_equal 0, plain.reload.balance
  end

  test "debt accounts must be Loan or OtherAsset in the same family" do
    account = accounts(:depository)
    account.counterparty = @batyr
    assert_not account.valid?

    loan = accounts(:loan)
    loan.counterparty = families(:empty).counterparties.create!(name: "Stranger")
    assert_not loan.valid?
  end

  private
    def record(kind, amount, currency: "USD")
      @recorder.call(kind: kind, account: @cash, counterparty: @batyr, amount: amount, currency: currency, date: 2.days.ago.to_date)
    end

    def debt_account(type, currency, balance)
      @family.accounts.create!(
        name: "#{type} #{currency}", balance: balance, currency: currency, counterparty: @batyr,
        accountable: type.constantize.new
      )
    end
end

require "test_helper"

class Capture::OperationSanitizerTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @trust_wallet = create_account("Trust Wallet", "USDT")
    @redotpay = create_account("RedotPay", "USD")
    @savings_usd = create_account("Savings (USD)", "USD")
    @context = Capture::ParseContext.new(family: @family, user: @user)
    @today = @context.today
  end

  test "a transfer between currencies becomes an exchange with the received amount from the rate table" do
    ExchangeRate.expects(:find_or_fetch_rate).with(from: "USDT", to: "USD", date: @today)
                .returns(ExchangeRate.new(from_currency: "USDT", to_currency: "USD", date: @today, rate: 0.99912))

    operations, questions = sanitize(transfer(@trust_wallet, @redotpay, amount: 15, confidence: 0.95))

    op = operations.sole
    assert_equal "exchange", op["kind"]
    assert_equal [ "15.0", "USDT", @trust_wallet.id, @redotpay.id ], op.values_at("amount", "currency", "account_id", "to_account_id")
    assert_equal "14.99", op["to_amount"], "15 × 0.99912 rounded to USD's two decimals"
    assert_equal true, op["to_amount_estimated"]
    assert_nil op["rate"]
    assert_equal Capture::OperationSanitizer::ESTIMATED_CONFIDENCE, op["confidence"]
    assert_operator op["confidence"], :<, Capture::AutoSavePolicy::MIN_CONFIDENCE
    assert_equal "Received amount estimated at 1 USDT = 0.99912 USD. If a different amount arrived, change it or say how much.", op["explanation"]
    assert_empty questions
  end

  test "the explanation and question follow the capture's locale" do
    ExchangeRate.stubs(:find_or_fetch_rate).returns(ExchangeRate.new(from_currency: "USDT", to_currency: "USD", date: @today, rate: 1))

    op = sanitize(transfer(@trust_wallet, @redotpay, amount: 15), locale: "ru").first.sole

    assert_equal "15.0", op["to_amount"]
    assert_match "1 USDT = 1 USD", op["explanation"]
    assert_match "Полученная сумма", op["explanation"]
  end

  test "a cross-currency transfer keeps the amount the person said arrived" do
    ExchangeRate.expects(:find_or_fetch_rate).never

    op = sanitize(transfer(@trust_wallet, @redotpay, amount: 15, to_amount: "14.8", confidence: 0.9)).first.sole

    assert_equal [ "exchange", "14.8", 0.9 ], op.values_at("kind", "to_amount", "confidence")
    assert_nil op["explanation"]
    assert_nil op["to_amount_estimated"]
  end

  test "without a rate the exchange stays and a question asks how much arrived" do
    ExchangeRate.stubs(:find_or_fetch_rate).returns(nil)
    expense = { "kind" => "expense", "amount" => 3, "currency" => "USD", "account_id" => @redotpay.id, "confidence" => 0.9 }

    operations, questions = sanitize([ expense, transfer(@trust_wallet, @redotpay, amount: 15, confidence: 0.9) ])

    exchange = operations.second
    assert_equal "exchange", exchange["kind"]
    assert_nil exchange["to_amount"]
    assert_nil exchange["rate"]
    assert_operator exchange["confidence"], :<, Capture::AutoSavePolicy::MIN_CONFIDENCE
    assert_equal [ { "text" => "How much arrived in RedotPay (USD)?", "options" => [], "operation_index" => 1 } ], questions
  end

  test "a failing rate provider counts as no rate" do
    ExchangeRate.stubs(:find_or_fetch_rate).raises(Faraday::TimeoutError)

    operations, questions = sanitize(transfer(@trust_wallet, @redotpay, amount: 15))

    assert_equal "exchange", operations.sole["kind"]
    assert_equal 1, questions.size
  end

  test "an exchange within one currency becomes a transfer" do
    op = sanitize(transfer(@redotpay, @savings_usd, kind: "exchange", amount: 20, rate: "1", to_amount: "20", confidence: 0.9)).first.sole

    assert_equal "transfer", op["kind"]
    assert_not op.key?("rate")
    assert_not op.key?("to_amount")
    assert_equal 0.9, op["confidence"]
  end

  test "a transfer within one currency is left as it is" do
    ExchangeRate.expects(:find_or_fetch_rate).never
    raw = transfer(@redotpay, @savings_usd, amount: 20, confidence: 0.9, explanation: "from RedotPay to savings")

    operations, questions = sanitize(raw)

    assert_equal({ "kind" => "transfer", "amount" => "20.0", "currency" => "USD", "account_id" => @redotpay.id, "to_account_id" => @savings_usd.id,
                   "date" => @today.iso8601, "confidence" => 0.9, "explanation" => "from RedotPay to savings" }, operations.sole)
    assert_empty questions
  end

  test "an amount in another currency than the source account's is left for confirm to report" do
    ExchangeRate.expects(:find_or_fetch_rate).never

    op = sanitize(transfer(@trust_wallet, @redotpay, amount: 15, currency: "USD")).first.sole

    assert_equal [ "transfer", "USD" ], op.values_at("kind", "currency")
  end

  test "a repayment in another currency than the open debt keeps the operation and asks how much it covered" do
    batyr = owes_me(counterparties(:batyr), 18, "USD")
    cash_tmt = create_account("Cash (TMT)", "TMT")

    operations, questions = sanitize(debt("collect_debt", cash_tmt, batyr, amount: 325, currency: "TMT", confidence: 0.95))

    op = operations.sole
    assert_equal [ "collect_debt", "325.0", "TMT", cash_tmt.id ], op.values_at("kind", "amount", "currency", "account_id")
    assert_equal Capture::OperationSanitizer::ESTIMATED_CONFIDENCE, op["confidence"]
    assert_operator op["confidence"], :<, Capture::AutoSavePolicy::MIN_CONFIDENCE
    assert_equal [ { "text" => "Batyr owes you 18 USD. How much of that did the 325 TMT pay off?", "options" => [], "operation_index" => 0 } ], questions
  end

  test "a debt paid in another currency at a rate stays on the account the money went into" do
    owes_me(counterparties(:batyr), 18, "USD")
    cash_tmt = create_account("Cash (TMT)", "TMT")
    cash_usd = create_account("Cash (USD)", "USD")

    operations, questions = sanitize(debt("collect_debt", cash_tmt, counterparties(:batyr), amount: 18, currency: "USD", rate: "18.0556", confidence: 0.95))

    op = operations.sole
    assert_equal [ "18.0", "USD", cash_tmt.id, "18.0556" ], op.values_at("amount", "currency", "account_id", "rate")
    assert_not_equal cash_usd.id, op["account_id"]
    assert_equal 0.95, op["confidence"]
    assert_empty questions
  end

  test "a repayment larger than the open debt asks whether part of it was for something else" do
    owes_me(counterparties(:batyr), 18, "USD")

    operations, questions = sanitize(debt("collect_debt", @redotpay, counterparties(:batyr), amount: 30, currency: "USD", confidence: 0.95), locale: "ru")

    assert_equal Capture::OperationSanitizer::ESTIMATED_CONFIDENCE, operations.sole["confidence"]
    assert_equal "Долг Batyr перед вами всего 18 USD. Все 30 USD — возврат долга, или часть за что-то другое?", questions.sole["text"]
  end

  test "paying back what the family owes is checked against the family's side of the debt" do
    owes_me(counterparties(:batyr), 3, "USD", accountable_type: "Loan")

    _operations, questions = sanitize(debt("repay_debt", @redotpay, counterparties(:batyr), amount: 5, currency: "USD"))
    assert_equal "You owe Batyr only 3 USD. Was all of the 5 USD a repayment, or was part of it for something else?", questions.sole["text"]

    counterparties(:batyr).accounts.update_all(balance: 0)
    _operations, questions = sanitize(debt("collect_debt", @redotpay, counterparties(:batyr), amount: 5, currency: "USD"))
    assert_empty questions, "nothing open: an earlier debt Atlantis never saw"
  end

  test "a repayment within the open debt raises no question" do
    owes_me(counterparties(:batyr), 18, "USD")

    operations, questions = sanitize(debt("collect_debt", @redotpay, counterparties(:batyr), amount: 18, currency: "USD", confidence: 0.95))

    assert_equal 0.95, operations.sole["confidence"]
    assert_empty questions
  end

  test "a repayment at a rate in a currency with nothing open is recorded in the currency the money moved in" do
    owes_me(counterparties(:batyr), 0, "USD")
    cash_tmt = create_account("Cash (TMT)", "TMT")

    operations, questions = sanitize(debt("collect_debt", cash_tmt, counterparties(:batyr), amount: "5.60", currency: "USD", rate: "17.8571"))

    assert_equal [ "100.0", "TMT", cash_tmt.id ], operations.sole.values_at("amount", "currency", "account_id")
    assert_nil operations.sole["rate"]
    assert_empty questions
  end

  test "an account the person named by the start of its name keeps the operation" do
    raw = { "kind" => "lend", "amount" => 15, "currency" => "USDT", "account_id" => @redotpay.id, "counterparty" => { "name" => "Batyr" } }

    assert_equal @redotpay.id, sanitize(raw, input_text: "Перевел 15 usdt from redot to Batyr").first.sole["account_id"]
    assert_equal @trust_wallet.id, sanitize(raw, input_text: "Перевел 15 usdt to Batyr").first.sole["account_id"]
  end

  private
    def sanitize(raws, locale: "en", input_text: nil)
      Capture::OperationSanitizer.new(@context, locale: locale, input_text: input_text).operations(Array.wrap(raws))
    end

    def transfer(from, to, **attributes)
      { "kind" => "transfer", "currency" => from.currency, "account_id" => from.id, "to_account_id" => to.id }.merge(attributes.stringify_keys)
    end

    def debt(kind, account, counterparty, **attributes)
      { "kind" => kind, "account_id" => account.id, "counterparty" => { "name" => counterparty.name } }.merge(attributes.stringify_keys)
    end

    # A person's debt account with a synced balance, as the People list reads it.
    def owes_me(counterparty, amount, currency, accountable_type: "OtherAsset")
      Account.create_and_sync(
        { family: @family, owner: @user, counterparty: counterparty, name: counterparty.debt_account_name(accountable_type, currency),
          balance: amount, currency: currency, accountable_type: accountable_type,
          accountable_attributes: accountable_type == "Loan" ? { subtype: "other" } : {} },
        skip_initial_sync: true
      )
      counterparty
    end

    def create_account(name, currency)
      @family.accounts.create_and_sync(
        { name: name, balance: 0, currency: currency, accountable_type: "Depository", owner: @user },
        skip_initial_sync: true
      )
    end
end

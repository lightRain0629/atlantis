require "test_helper"

class Assistant::Function::CaptureToolsTest < ActiveSupport::TestCase
  include CaptureTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @account = accounts(:depository)
  end

  test "the capture tools are on the shared chat and MCP registry" do
    names = Assistant.function_classes(@user).map(&:name)

    assert_includes names, "record_capture"
    assert_includes names, "answer_capture"
    assert_includes names, "confirm_capture"
    assert_includes names, "undo_capture"
    assert_includes names, "get_captures"
    assert_includes names, "get_people"
  end

  test "a recorded sentence becomes a draft, saved on confirm and removed on undo" do
    parser = stub_capture_parser(operations: [ expense_operation(account: @account, "summary" => "Expense 25 USD · Checking") ])

    result = tool(:record_capture).call("text" => "coffee 25", "mode" => "draft")

    assert result[:success]
    assert_equal "draft", result[:status]
    assert_equal "coffee 25", parser.calls.sole.input_text
    assert_equal "assistant", Capture.find(result[:capture_id]).source
    assert_equal [ "expense", "25.00", "Coffee" ], result[:operations].sole.values_at(:kind, :amount, :name)
    assert_match "confirm_capture", result[:next_step]

    confirmed = nil
    assert_difference "Entry.count", 1 do
      confirmed = tool(:confirm_capture).call("capture_id" => result[:capture_id])
    end
    assert_equal "confirmed", confirmed[:status]
    assert_match "undo_capture", confirmed[:next_step]

    undone = nil
    assert_difference "Entry.count", -1 do
      undone = tool(:undo_capture).call("capture_id" => result[:capture_id])
    end
    assert_equal "discarded", undone[:status]
  end

  test "undoing a capture twice succeeds both times and the second changes nothing" do
    stub_capture_parser(operations: [ expense_operation(account: @account) ])
    capture_id = tool(:record_capture).call("text" => "coffee 25", "mode" => "draft")[:capture_id]
    tool(:confirm_capture).call("capture_id" => capture_id)

    first = nil
    assert_difference "Entry.count", -1 do
      first = tool(:undo_capture).call("capture_id" => capture_id)
    end
    assert first[:success]
    assert_equal "discarded", first[:status]
    assert_match "Undone", first[:next_step]

    discarded_at = Capture.find(capture_id).discarded_at
    second = nil
    assert_no_difference "Entry.count" do
      second = tool(:undo_capture).call("capture_id" => capture_id)
    end
    assert second[:success]
    assert_equal "discarded", second[:status]
    assert_match "Already undone", second[:next_step]
    assert_equal discarded_at, Capture.find(capture_id).discarded_at
  end

  test "confirm with corrected operations keeps the parsed fields it doesn't change" do
    stub_capture_parser(operations: [ expense_operation(account: @account) ])
    capture_id = tool(:record_capture).call("text" => "coffee 25", "mode" => "draft")[:capture_id]

    result = tool(:confirm_capture).call("capture_id" => capture_id, "operations" => [ { "index" => 0, "amount" => "30" } ])

    assert_equal "confirmed", result[:status]
    entry = Capture.find(capture_id).entries.sole
    assert_equal [ 30, @account.id, "Coffee" ], [ entry.amount, entry.account_id, entry.name ]
  end

  test "operations the assistant worked out itself skip the server parser" do
    parser = stub_capture_parser

    result = tool(:record_capture).call("text" => "lunch 12", "mode" => "draft", "operations" => [ expense_operation(account: @account, "amount" => "12", "name" => "Lunch") ])

    assert_empty parser.calls
    assert_equal "draft", result[:status]
    assert_equal "assistant", Capture.find(result[:capture_id]).parser
    assert_equal [ "12.00", "Lunch" ], result[:operations].sole.values_at(:amount, :name)
  end

  # The model once added a 0.15 fee with create_transaction after the capture
  # had already recorded it.
  test "a saved capture lists every record it created, fee legs included" do
    apple = create_account("Apple Balance", "USD")
    stub_capture_parser(operations: [ transfer_operation(from: @account, to: apple, "amount" => "15", "fee" => { "amount" => "0.15", "currency" => "USD" }) ])

    draft = tool(:record_capture).call("text" => "moved 15 to apple balance with 0.15 usd fee", "mode" => "draft")
    assert_equal({ "amount" => "0.15", "currency" => "USD" }, draft[:operations].sole[:fee])
    assert_nil draft[:records]

    saved = tool(:confirm_capture).call("capture_id" => draft[:capture_id])

    rows = saved[:records].map { |r| r.values_at(:kind, :amount, :direction, :currency, :account) }
    assert_equal [
      [ "transfer", "15.0", "out", "USD", @account.name ],
      [ "transfer", "15.0", "in", "USD", "Apple Balance" ],
      [ "fee", "0.15", "out", "USD", @account.name ]
    ], rows
    assert_equal I18n.t("models.category.defaults.fees"), saved[:records].last[:category]
    assert_match "fees included: don't record any of it again", saved[:next_step]
    assert_includes Assistant::Function::RecordCapture.description, "never create any of them again"
    assert_includes Assistant::Function::ConfirmCapture.description, "don't create any of them again"
  end

  # The model once showed an estimated "14.99 USD" as if it was what arrived.
  test "an estimated received amount is flagged until the user gives the real one" do
    usdt = create_account("Trust Wallet", "USDT")
    usd = create_account("RedotPay", "USD")
    ExchangeRate.stubs(:find_or_fetch_rate).returns(ExchangeRate.new(from_currency: "USDT", to_currency: "USD", date: Date.current, rate: 0.99912))

    draft = tool(:record_capture).call("text" => "sent 15 usdt to redotpay", "mode" => "draft",
                                       "operations" => [ transfer_operation(from: usdt, to: usd, "amount" => "15", "confidence" => 0.95) ])

    row = draft[:operations].sole
    assert_equal [ "exchange", "14.99", true ], row.values_at(:kind, :to_amount, :to_amount_estimated)
    assert_match "estimated at 1 USDT = 0.99912 USD", row[:explanation]
    assert_match "Operation 0: to_amount is an estimate", draft[:next_step]
    assert_match "ask how much actually arrived", draft[:next_step]

    saved = tool(:confirm_capture).call("capture_id" => draft[:capture_id], "operations" => [ { "index" => 0, "to_amount" => "15.02" } ])

    assert_equal "confirmed", saved[:status]
    assert_equal [ "15.02", nil, nil ], saved[:operations].sole.values_at(:to_amount, :to_amount_estimated, :explanation)
    assert_no_match "estimate", saved[:next_step]
    assert_equal 15.02, saved[:records].find { |r| r[:direction] == "in" }[:amount].to_f
  end

  test "a saved estimate still tells the model to ask how much arrived" do
    usdt = create_account("Trust Wallet", "USDT")
    usd = create_account("RedotPay", "USD")
    ExchangeRate.stubs(:find_or_fetch_rate).returns(ExchangeRate.new(from_currency: "USDT", to_currency: "USD", date: Date.current, rate: 0.99912))
    draft = tool(:record_capture).call("text" => "sent 15 usdt to redotpay", "mode" => "draft",
                                       "operations" => [ transfer_operation(from: usdt, to: usd, "amount" => "15") ])

    saved = tool(:confirm_capture).call("capture_id" => draft[:capture_id])

    assert_equal true, saved[:operations].sole[:to_amount_estimated]
    assert_match "offer to undo this capture and record it again", saved[:next_step]
  end

  test "questions are answered by id and the capture is read again" do
    stub_capture_parser(
      { questions: [ { "text" => "Was the 100 to Batyr a payment or a loan?", "options" => [ "Payment", "Loan" ] } ] },
      { operations: [ expense_operation(account: @account, "amount" => "100", "name" => "Batyr") ] }
    )

    asked = tool(:record_capture).call("text" => "sent 100 to Batyr")
    assert_equal "needs_input", asked[:status]
    assert_match "answer_capture", asked[:next_step]
    question_id = asked[:questions].sole["id"]

    answered = tool(:answer_capture).call("capture_id" => asked[:capture_id], "answers" => [ { "question_id" => question_id, "text" => "Payment" } ])

    assert_equal "draft", answered[:status]
    assert_equal "100.00", answered[:operations].sole[:amount]
  end

  test "a capture that can't be confirmed yet reports why" do
    stub_capture_parser(questions: [ { "text" => "Which account did the money come from?" } ])
    capture_id = tool(:record_capture).call("text" => "spent 10")[:capture_id]

    result = tool(:confirm_capture).call("capture_id" => capture_id)

    assert_equal false, result[:success]
    assert_equal "capture_needs_input", result[:error]
  end

  test "another user's capture is not found" do
    stub_capture_parser(operations: [ expense_operation(account: @account) ])
    other, = Capture.start!(user: users(:family_member), text: "coffee", mode: "draft")

    assert_equal "capture_not_found", tool(:confirm_capture).call("capture_id" => other.id)[:error]
    assert_equal "capture_not_found", tool(:undo_capture).call("capture_id" => other.id)[:error]
    assert_not_includes tool(:get_captures).call({})[:captures].map { |c| c[:capture_id] }, other.id
  end

  test "get_captures lists recent captures newest first and filters saved ones" do
    stub_capture_parser(operations: [ expense_operation(account: @account) ])
    draft = tool(:record_capture).call("text" => "first", "mode" => "draft")[:capture_id]
    saved = tool(:record_capture).call("text" => "second", "mode" => "draft")[:capture_id]
    tool(:confirm_capture).call("capture_id" => saved)

    all = tool(:get_captures).call({})[:captures].map { |c| c[:capture_id] }
    assert_equal [ saved, draft ], all.first(2)
    assert_equal [ saved ], tool(:get_captures).call("status" => "saved")[:captures].map { |c| c[:capture_id] }
    assert_equal "invalid_status", tool(:get_captures).call("status" => "pending")[:error]
  end

  test "get_people lists what is open with each person from accounts the user can see" do
    batyr = counterparties(:batyr)
    Account.create_and_sync(
      { family: @family, owner: @user, counterparty: batyr, name: batyr.debt_account_name("OtherAsset", "USD"),
        balance: 18, currency: "USD", accountable_type: "OtherAsset" },
      skip_initial_sync: true
    )

    people = tool(:get_people).call({})[:people]

    assert_equal [ "Batyr" ], people.map { |p| p[:name] }
    assert_equal [ { currency: "USD", owes_me: 18.0, i_owe: 0.0, net: 18.0 } ], people.sole[:balances]
    assert_equal [ "Batyr" ], tool(:get_people).call("name" => "батыр")[:people].map { |p| p[:name] }
    assert_includes tool(:get_people).call("include_settled" => true)[:people].map { |p| p[:name] }, "Arslan"
  end

  private
    def tool(name)
      Assistant.function_classes(@user).find { |fn| fn.name == name.to_s }.new(@user)
    end

    def create_account(name, currency)
      @family.accounts.create_and_sync(
        { name: name, balance: 0, currency: currency, accountable_type: "Depository", owner: @user },
        skip_initial_sync: true
      )
    end
end

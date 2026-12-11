require "test_helper"
require Rails.root.join("test/support/capture_test_helper").to_s

class CaptureTest < ActiveSupport::TestCase
  include CaptureTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @account = accounts(:depository)
  end

  test "start! stores the parser's operations as a draft" do
    parser = stub_capture_parser(operations: [ expense_operation.except("date").merge("amount" => 25, "currency" => "usd") ])

    capture, created = Capture.start!(user: @user, text: "coffee 25", source: "siri", mode: "draft")

    assert created
    assert_equal [ capture ], parser.calls
    assert capture.draft?
    assert_equal "siri", capture.source
    operation = capture.operations.first
    assert_equal 0, operation["index"]
    assert_equal "25.00", operation["amount"]
    assert_equal "USD", operation["currency"]
    assert_equal @family.local_date.iso8601, operation["date"]
    assert_equal "Expense 25 USD · Checking Account", operation["summary"]
    assert_equal "Expense 25 USD · Checking Account. Save?", capture.speech
  end

  test "start! with questions needs input and speaks the first question" do
    stub_capture_parser(questions: [ { "id" => "q1", "text" => "Lent or paid?", "options" => [ "Lent", "Paid" ], "operation_index" => 0 } ])

    capture, = Capture.start!(user: @user, text: "gave Arslan 50")

    assert capture.needs_input?
    assert_equal "Lent or paid?", capture.speech
  end

  test "start! returns the earlier capture for a repeated client_ref" do
    stub_capture_parser
    first, = Capture.start!(user: @user, text: "coffee", client_ref: "abc")

    assert_no_difference "Capture.count" do
      again, created = Capture.start!(user: @user, text: "coffee", client_ref: "abc")
      assert_equal first, again
      assert_not created
    end
  end

  test "start! keeps a capture whose parse failed, and logs why" do
    Capture.stubs(:parser).returns(->(_capture) { raise "parser down" })

    capture = nil
    assert_difference [ "Capture.count", "DebugLogEntry.count" ], 1 do
      capture, created = Capture.start!(user: @user, text: "coffee", client_ref: "retry-me")
      assert created
    end

    assert capture.failed?
    assert_equal "The capture could not be parsed", capture.parse_error
    assert_equal I18n.t("captures.speech.failed"), capture.speech
    assert_match "parser down", DebugLogEntry.order(:created_at).last.message
  end

  test "a failing family AI key fails the capture with its own code, cleared by a successful retry" do
    Capture.stubs(:parser).returns(->(_capture) { raise Capture::FamilyAiKeyFailedError.new(reason: :no_credit) })

    capture, = Capture.start!(user: @user, text: "coffee", client_ref: "family-key")

    assert capture.failed?
    assert_equal "family_ai_key_failed", capture.parse_error_code
    assert_match "(no credit)", capture.parse_error
    assert_match "Capture::FamilyAiKeyFailedError", DebugLogEntry.order(:created_at).last.message

    stub_capture_parser(operations: [ expense_operation ])
    capture, = Capture.start!(user: @user, text: "coffee", client_ref: "family-key")

    assert_nil capture.parse_error_code
    assert_nil capture.parse_error
  end

  test "a retry with the client_ref of a failed capture parses it again" do
    Capture.stubs(:parser).returns(->(_capture) { raise "parser down" })
    failed, = Capture.start!(user: @user, text: "coffee", client_ref: "retry-me")

    stub_capture_parser(operations: [ expense_operation ])
    retried, created = Capture.start!(user: @user, text: "coffee", client_ref: "retry-me")

    assert_equal failed.id, retried.id
    assert_not created
    assert retried.draft?
    assert_nil retried.parse_error
  end

  test "an unexpected error while parsing marks the capture failed and is raised again" do
    stub_capture_parser(operations: [ expense_operation ])
    Capture.any_instance.stubs(:normalize_questions).raises(ActiveRecord::StatementInvalid, "connection lost")

    assert_raises(ActiveRecord::StatementInvalid) { Capture.start!(user: @user, text: "coffee", client_ref: "boom") }

    capture = @user.captures.find_by!(client_ref: "boom")
    assert capture.failed?
    assert_equal "The capture could not be parsed", capture.parse_error
  end

  test "a failed capture without a client_ref parses again on an empty answer" do
    Capture.stubs(:parser).returns(->(_capture) { raise "parser down" })
    capture, = Capture.start!(user: @user, text: "coffee")
    assert capture.failed?

    stub_capture_parser(operations: [ expense_operation ])
    capture.answer!([])

    assert capture.reload.draft?
    assert_nil capture.parse_error
    assert_equal 1, capture.operations.size
  end

  test "answers on a failed capture, or an empty answer on any other capture, are refused" do
    failed = create_capture(status: "failed")
    assert_raises(Capture::NotEditableError) { failed.answer!([ { "question_id" => "q1", "text" => "x" } ]) }

    draft = create_capture(status: "needs_input", questions: [ { "id" => "q1", "text" => "?" } ])
    assert_raises(Capture::InvalidError) { draft.answer!([]) }
  end

  test "a retry while the first request is still parsing is told to wait" do
    parsing = create_capture(status: "parsing", client_ref: "slow")

    error = assert_raises(Capture::InProgressError) { Capture.start!(user: @user, text: "coffee", client_ref: "slow") }
    assert_equal 2, error.retry_after
    assert parsing.reload.parsing?
  end

  test "a capture left parsing past the timeout is parsed again by a retry" do
    stuck = create_capture(status: "parsing", client_ref: "stuck")
    stuck.update_columns(updated_at: 3.minutes.ago)
    stub_capture_parser(operations: [ expense_operation ])

    retried, = Capture.start!(user: @user, text: "coffee", client_ref: "stuck")

    assert_equal stuck.id, retried.id
    assert retried.draft?
  end

  test "a parsing capture can't be edited, confirmed or discarded" do
    capture = create_capture(status: "parsing", operations: [ expense_operation ])

    assert_raises(Capture::InProgressError) { capture.replace_operations!([ expense_operation ]) }
    assert_raises(Capture::InProgressError) { capture.confirm! }
    assert_raises(Capture::InProgressError) { capture.discard! }
  end

  test "a failed capture can be discarded" do
    capture = create_capture(status: "failed")

    capture.discard!

    assert capture.reload.discarded?
  end

  test "confirming an expense creates an outflow transaction" do
    category = categories(:food_and_drink)
    tag = tags(:one)
    capture = create_capture(operations: [ expense_operation(category_id: category.id, tag_ids: [ tag.id ], notes: "with milk") ])

    assert_difference [ "Entry.count", "Transaction.count" ], 1 do
      capture.confirm!
    end

    entry = Entry.find(capture.entry_ids.sole)
    assert capture.confirmed?
    assert capture.confirmed_at.present?
    assert_equal 25, entry.amount
    assert_equal "USD", entry.currency
    assert_equal "Coffee", entry.name
    assert_equal "with milk", entry.notes
    assert_equal "capture:#{capture.id}:0", entry.idempotency_key
    assert_equal category, entry.transaction.category
    assert_equal [ tag ], entry.transaction.tags
    assert_equal "Saved: Expense 25 USD · Food & Drink · Checking Account.", capture.speech
  end

  test "confirming an income creates an inflow transaction" do
    capture = create_capture(operations: [ expense_operation(kind: "income", name: nil, category_id: categories(:income).id) ])

    capture.confirm!

    entry = Entry.find(capture.entry_ids.sole)
    assert_equal(-25, entry.amount)
    assert_equal categories(:income).name, entry.name
  end

  test "an expense in another currency keeps its rate, and a fee becomes its own entry" do
    capture = create_capture(operations: [ expense_operation(currency: "EUR", amount: "10", rate: "1.1", fee: { "amount" => "1", "currency" => "USD" }) ])

    assert_difference "Entry.count", 2 do
      capture.confirm!
    end

    expense, fee = capture.entry_ids.map { |id| Entry.find(id) }
    assert_equal "EUR", expense.currency
    assert_equal 1.1, expense.transaction.exchange_rate
    assert_nil fee.transaction.exchange_rate
    assert_equal 1, fee.amount
    assert_equal "capture:#{capture.id}:0-fee", fee.idempotency_key
    assert_equal I18n.t("models.category.defaults.fees"), fee.transaction.category.name
  end

  test "a fee in the operation's currency converts at the operation's rate" do
    capture = create_capture(operations: [ expense_operation(currency: "EUR", amount: "10", rate: "1.1", fee: { "amount" => "1", "currency" => "EUR" }) ])

    capture.confirm!

    fee = Entry.find(capture.entry_ids.second)
    assert_equal "EUR", fee.currency
    assert_equal 1.1, fee.transaction.exchange_rate
  end

  test "a transfer's name replaces the generated leg names" do
    capture = create_capture(operations: [ transfer_operation(name: "Rent money", fee: { "amount" => "1" }) ])

    capture.confirm!

    outflow, inflow, fee = capture.entry_ids.map { |id| Entry.find(id) }
    assert_equal [ "Rent money", "Rent money" ], [ outflow.name, inflow.name ]
    assert_not_equal "Rent money", fee.name
  end

  test "an amount times rate too large to store is a validation error" do
    tmt = create_account("Cash (TMT)", "TMT")
    capture = create_capture(operations: [ transfer_operation(kind: "exchange", to: tmt, amount: "100000000000000", rate: "100000") ])

    error = assert_raises(Capture::InvalidError) { capture.confirm! }

    assert_equal [ "operations[0].record is too large to save" ], error.errors
    assert capture.reload.draft?
  end

  test "confirming a transfer goes through Transfer::Creator with its fee" do
    capture = create_capture(operations: [ transfer_operation(fee: { "amount" => "2", "currency" => "USD" }, notes: "monthly") ])

    assert_difference "Transfer.count", 1 do
      capture.confirm!
    end

    transfer = Transfer.joins(:outflow_transaction).find_by!(outflow_transaction: { id: Entry.find(capture.entry_ids.first).entryable_id })
    assert_equal accounts(:depository), transfer.from_account
    assert_equal accounts(:investment), transfer.to_account
    assert_equal 100, transfer.outflow_transaction.entry.amount
    assert_equal(-100, transfer.inflow_transaction.entry.amount)
    assert_equal 2, transfer.derived_source_fee_amount
    assert_equal "monthly", transfer.notes
    assert_equal 3, capture.entry_ids.size
  end

  test "confirming an exchange uses to_amount as the rate" do
    tmt = create_account("Cash (TMT)", "TMT")
    capture = create_capture(operations: [ transfer_operation(kind: "exchange", to: tmt, amount: "100", to_amount: "1950") ])

    capture.confirm!

    inflow = Entry.find(capture.entry_ids.second)
    assert_equal tmt, inflow.account
    assert_equal(-1950, inflow.amount)
    assert_equal "TMT", inflow.currency
  end

  test "confirming an exchange with a rate" do
    tmt = create_account("Cash (TMT)", "TMT")
    capture = create_capture(operations: [ transfer_operation(kind: "exchange", to: tmt, amount: "10", rate: "19.5") ])

    capture.confirm!

    assert_equal(-195, Entry.find(capture.entry_ids.second).amount)
  end

  test "confirming twice saves nothing new" do
    capture = create_capture(operations: [ expense_operation, transfer_operation ])
    capture.confirm!
    entry_ids = capture.entry_ids

    assert_no_difference [ "Entry.count", "Transfer.count" ] do
      capture.reload.confirm!
      Capture.find(capture.id).confirm!([ expense_operation(amount: "99") ])
    end

    assert_equal entry_ids, capture.reload.entry_ids
  end

  test "confirm is all or nothing" do
    tmt = create_account("Cash (TMT)", "TMT")
    too_large = transfer_operation(kind: "exchange", to: tmt, amount: "100000000000000", rate: "100000")
    capture = create_capture(operations: [ expense_operation, transfer_operation, too_large ])

    assert_no_difference [ "Entry.count", "Transfer.count" ] do
      assert_raises(Capture::InvalidError) { capture.confirm! }
    end

    assert capture.reload.draft?
    assert_empty capture.entry_ids
  end

  test "debt kinds are refused while there is no DebtRecorder" do
    Capture::Recorder.stubs(:debt_recorder).returns(nil)
    capture = create_capture(operations: [ expense_operation, expense_operation(kind: "borrow", counterparty: { "name" => "Batyr" }) ])

    assert_no_difference "Entry.count" do
      assert_raises(Capture::UnsupportedKindError) { capture.confirm! }
    end
  end

  test "debt kinds go to Counterparty::DebtRecorder when it is defined" do
    recorder_class = fake_debt_recorder
    capture = create_capture(operations: [ expense_operation(kind: "borrow", amount: "50", rate: "1", notes: "for rent", name: "From Batyr", counterparty: { "id" => nil, "name" => "Batyr" }) ])

    capture.confirm!

    family, arguments = recorder_class.received
    assert_equal @family, family
    assert_equal "borrow", arguments[:kind]
    assert_equal @account, arguments[:account]
    assert_equal({ name: "Batyr" }, arguments[:counterparty])
    assert_equal [ 50, "USD", Date.current, "for rent", 1 ], arguments.values_at(:amount, :currency, :date, :notes, :rate)
    assert_equal "capture:#{capture.id}:0", arguments[:idempotency_key]
    assert capture.confirmed?
    assert_equal 2, capture.entry_ids.size
    assert_equal [ "From Batyr" ], Entry.where(id: capture.entry_ids).distinct.pluck(:name)
  end

  test "a debt with a counterparty id passes only the id" do
    recorder_class = fake_debt_recorder
    batyr = counterparties(:batyr)
    capture = create_capture(operations: [ expense_operation(kind: "lend", counterparty: { "id" => batyr.id, "name" => "Someone else" }) ])

    capture.confirm!

    assert_equal({ id: batyr.id }, recorder_class.received.second[:counterparty])
  end

  test "DebtRecorder errors are validation errors and its not-found is not found" do
    error_class = Class.new(StandardError)
    Capture::Recorder.stubs(:debt_recorder_error).returns(error_class)
    capture = create_capture(operations: [ expense_operation, expense_operation(kind: "borrow", counterparty: { "name" => "Batyr" }) ])

    fake_debt_recorder { raise error_class, "Idempotency key was already used for a different record" }
    error = assert_no_difference("Entry.count") { assert_raises(Capture::InvalidError) { capture.confirm! } }
    assert_equal [ "operations[1].record Idempotency key was already used for a different record" ], error.errors

    fake_debt_recorder { raise ActiveRecord::RecordNotFound }
    assert_no_difference("Entry.count") { assert_raises(ActiveRecord::RecordNotFound) { capture.reload.confirm! } }
    assert capture.reload.draft?
  end

  test "another family's account is not found and nothing is saved" do
    other_account = create_account("Other", "USD", family: families(:empty))
    capture = create_capture(operations: [ expense_operation, expense_operation(account: other_account) ])

    assert_no_difference "Entry.count" do
      assert_raises(ActiveRecord::RecordNotFound) { capture.confirm! }
    end
    assert capture.reload.draft?
  end

  test "another family's category is not found" do
    other_category = families(:empty).categories.create!(name: "Theirs")
    capture = create_capture(operations: [ expense_operation(category_id: other_category.id) ])

    assert_raises(ActiveRecord::RecordNotFound) { capture.confirm! }
  end

  test "an account shared read-only is refused" do
    member = users(:family_member)
    capture = create_capture(user: member, operations: [ expense_operation(account: accounts(:credit_card)) ])

    assert_raises(Capture::AccountNotWritableError) { capture.confirm! }
  end

  test "invalid operations list every problem" do
    capture = create_capture

    error = assert_raises(Capture::InvalidError) do
      capture.replace_operations!([ { "kind" => "expense", "amount" => "-3", "currency" => "XXX", "date" => "soon" }, { "kind" => "gift" } ])
    end

    assert_includes error.errors, "operations[0].amount must be greater than 0"
    assert_includes error.errors, "operations[0].currency must be a known currency code"
    assert_includes error.errors, "operations[0].date must be a date (YYYY-MM-DD)"
    assert_includes error.errors, "operations[0].account_id is required"
    assert_includes error.errors, "operations[1].kind must be one of expense, income, transfer, exchange, borrow, lend, repay_debt, collect_debt"
  end

  test "amounts must fit entries.amount" do
    {
      "1e30" => "operations[0].amount must have at most 15 digits before the decimal point",
      "1000000000000000" => "operations[0].amount must have at most 15 digits before the decimal point",
      "0.00001" => "operations[0].amount must have at most 4 decimal places",
      "0" => "operations[0].amount must be greater than 0",
      "-5" => "operations[0].amount must be greater than 0",
      "abc" => "operations[0].amount must be a decimal number"
    }.each do |amount, message|
      assert_equal [ message ], operation_errors(expense_operation(amount: amount)), amount
    end

    assert_empty operation_errors(expense_operation(amount: "999999999999999.9999"))
    assert_equal [ "operations[0].fee.amount must have at most 4 decimal places" ], operation_errors(expense_operation(fee: { "amount" => "0.00001" }))
    assert_equal [ "operations[0].rate must have at most 12 decimal places" ], operation_errors(expense_operation(rate: "0.0000000000001"))
  end

  test "dates must be within ten years back and one year ahead" do
    today = @family.local_date

    assert_empty operation_errors(expense_operation(date: (today + 1.year).iso8601))
    assert_empty operation_errors(expense_operation(date: (today - 10.years).iso8601))
    message = "operations[0].date must be between #{(today - 10.years).iso8601} and #{(today + 1.year).iso8601}"
    assert_equal [ message ], operation_errors(expense_operation(date: (today + 1.year + 1.day).iso8601))
    assert_equal [ message ], operation_errors(expense_operation(date: (today - 10.years - 1.day).iso8601))
  end

  test "wrong types are errors, not dropped" do
    assert_equal [ "operations[0].fee must be an object" ], operation_errors(expense_operation(fee: "5"))
    assert_equal [ "operations[0].tag_ids must be an array of ids" ], operation_errors(expense_operation(tag_ids: tags(:one).id))
    assert_equal [ "operations[0].counterparty must be an object" ], operation_errors(expense_operation(kind: "borrow", counterparty: "Batyr"))
    assert_equal [ "operations[0].amount must be a single value" ], operation_errors(expense_operation(amount: { "value" => 5 }))
    assert_equal [ "operations[0] must be an object" ], operation_errors("expense 5")
    assert_equal [ "operations[0].confidence must be a number from 0 to 1" ], operation_errors(expense_operation(confidence: 3))
  end

  test "fields a kind has no use for are refused" do
    category = categories(:food_and_drink).id
    assert_equal [ "operations[0].category_id is not supported on transfer operations", "operations[0].to_amount is not supported on transfer operations" ],
      operation_errors(transfer_operation(category_id: category, to_amount: "100"))
    assert_equal [ "operations[0].merchant_id is not supported on exchange operations" ],
      operation_errors(transfer_operation(kind: "exchange", rate: "2", merchant_id: SecureRandom.uuid))
    assert_equal [ "operations[0].tag_ids is not supported on borrow operations", "operations[0].fee is not supported on borrow operations" ],
      operation_errors(expense_operation(kind: "borrow", counterparty: { "name" => "Batyr" }, tag_ids: [ tags(:one).id ], fee: { "amount" => "1" }))
  end

  test "a transfer between currencies must be an exchange" do
    tmt = create_account("Cash (TMT)", "TMT")
    capture = create_capture

    error = assert_raises(Capture::InvalidError) { capture.replace_operations!([ transfer_operation(to: tmt) ]) }

    assert_equal [ "operations[0].to_account_id has a different currency (TMT); use kind exchange" ], error.errors
    assert_equal "Checking Account (USD) and Cash (TMT) use different currencies. Say how much arrived, or record it as an exchange.", error.message
    assert_equal [ { operation_index: 0, field: "to_account_id", code: "currency_mismatch", message: error.message,
                     account: { id: accounts(:depository).id, name: "Checking Account", currency: "USD" },
                     to_account: { id: tmt.id, name: "Cash (TMT)", currency: "TMT" } } ], error.details
  end

  test "an exchange within one currency and an amount its source doesn't hold are explained in the capture's locale" do
    savings = create_account("Savings", "USD")
    capture = create_capture(locale: "ru")

    error = assert_raises(Capture::InvalidError) do
      capture.replace_operations!([ transfer_operation(to: savings, kind: "exchange", rate: "1", currency: "EUR") ])
    end

    assert_equal %w[currency_not_source same_currency], error.details.map { |d| d[:code] }
    assert_equal "Деньги уходят со счёта Checking Account (USD), поэтому сумма должна быть в USD, а не в EUR.", error.message
    assert_equal "EUR", error.details.first[:currency]
    assert_equal 2, error.errors.size
  end

  test "replace_operations! stores the edited operations without saving records" do
    capture = captures(:draft)

    assert_no_difference "Entry.count" do
      capture.replace_operations!([ expense_operation(amount: "30") ])
    end

    assert_equal "30.00", capture.reload.operations.first["amount"]
  end

  test "only drafts can be edited, discarded or answered" do
    capture = create_capture(status: "confirmed")

    assert_raises(Capture::NotEditableError) { capture.replace_operations!([ expense_operation ]) }
    assert_raises(Capture::NotEditableError) { capture.discard! }
    assert_raises(Capture::NotEditableError) { capture.answer!([ { "question_id" => "q1", "text" => "x" } ]) }
  end

  test "a capture with questions cannot be confirmed" do
    capture = create_capture(status: "needs_input", operations: [ expense_operation ], questions: [ { "id" => "q1", "text" => "?" } ])

    assert_raises(Capture::NeedsInputError) { capture.confirm! }
  end

  test "answer! parses again with the answers" do
    parser = stub_capture_parser(operations: [ expense_operation ])
    capture = create_capture(status: "needs_input", questions: [ { "id" => "q1", "text" => "Which account?" } ])

    capture.answer!([ { "question_id" => "q1", "text" => "Checking" } ])

    assert_equal [ { "question_id" => "q1", "text" => "Checking" } ], parser.calls.sole.answers
    assert capture.draft?
    assert_equal 1, capture.operations.size
  end

  test "answer! refuses an unknown question" do
    capture = create_capture(status: "needs_input", questions: [ { "id" => "q1", "text" => "?" } ])

    assert_raises(Capture::InvalidError) { capture.answer!([ { "question_id" => "q9", "text" => "x" } ]) }
  end

  test "undo! deletes every created entry, transfers included" do
    capture = create_capture(operations: [ expense_operation, transfer_operation(fee: { "amount" => "1" }) ])
    capture.confirm!

    assert_difference [ "Entry.count" ], -4 do
      assert_difference "Transfer.count", -1 do
        capture.undo!
      end
    end

    assert capture.discarded?
    assert_empty capture.entry_ids

    assert_no_difference "Entry.count" do
      capture.undo!
    end
  end

  test "undo! is refused after the window and for drafts" do
    capture = create_capture(operations: [ expense_operation ])
    assert_raises(Capture::NotUndoableError) { capture.undo! }

    capture.confirm!
    capture.update_columns(created_at: 8.days.ago)

    assert_raises(Capture::UndoWindowExpiredError) { capture.undo! }
    assert capture.reload.confirmed?
  end

  test "discard! discards a draft" do
    capture = captures(:draft)

    capture.discard!

    assert capture.reload.discarded?
    assert capture.discarded_at.present?
  end

  private
    def operation_errors(operation)
      Capture::Operation.new(operation, index: 0).shape_errors(today: @family.local_date)
    end

    # A stand-in for A3's Counterparty::DebtRecorder with its real signature.
    # It records what it was called with and returns a transfer's two entries,
    # or runs `behaviour` instead.
    def fake_debt_recorder(&behaviour)
      recorder_class = Class.new do
        cattr_accessor :received, :behaviour

        def initialize(family:)
          @family = family
        end

        def call(**arguments)
          self.class.received = [ @family, arguments ]
          return instance_exec(&self.class.behaviour) if self.class.behaviour

          account = arguments[:account]
          [ -1, 1 ].map do |sign|
            Entry.create!(account: account, name: "Debt", date: arguments[:date], currency: account.currency,
                          amount: sign * arguments[:amount], idempotency_key: "#{arguments[:idempotency_key]}#{'-inflow' if sign.positive?}", entryable: Transaction.new)
          end
        end
      end
      recorder_class.behaviour = behaviour
      Capture::Recorder.stubs(:debt_recorder).returns(recorder_class)
      recorder_class
    end

    def create_account(name, currency, family: @family)
      family.accounts.create!(name: name, accountable: Depository.new, balance: 0, currency: currency)
    end
end

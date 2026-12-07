require "test_helper"
require Rails.root.join("test/support/capture_test_helper").to_s

class Capture::DeviceParserTest < ActiveSupport::TestCase
  include CaptureTestHelper
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @cash = @family.accounts.create!(name: "Cash (USD)", accountable: Depository.new, balance: 0, currency: "USD")
    @category = categories(:food_and_drink)
    @other_family = families(:empty)
    @foreign_account = @other_family.accounts.create!(name: "Theirs", accountable: Depository.new, balance: 0, currency: "EUR")
    @foreign_category = @other_family.categories.create!(name: "Their food")
  end

  test "phone operations are sanitized like the LLM's and the server parser isn't asked" do
    server = stub_capture_parser

    capture, = Capture.start!(user: @user, text: "coffee 25", mode: "draft", parser: "device:rules", operations: [
      { "kind" => "expense", "amount" => "25,00", "currency" => "usd", "account_id" => @cash.id,
        "category_id" => @category.id, "name" => "Coffee", "confidence" => 3, "date" => "2999-01-01", "to_account_id" => @cash.id },
      { "kind" => "teleport", "amount" => 5, "currency" => "USD", "account_id" => @cash.id }
    ])

    assert_empty server.calls
    assert capture.draft?
    assert_equal "device:rules", capture.parser
    assert_equal 1, capture.operations.size
    op = capture.operations.first
    assert_equal [ "25.00", "USD", @cash.id, @category.id, 1.0 ], op.values_at("amount", "currency", "account_id", "category_id", "confidence")
    assert_equal @family.local_date.iso8601, op["date"], "an impossible date falls back to today"
    assert_nil op["to_account_id"], "a field the kind can't use is dropped"
  end

  test "phone operations are auto-saved under the same policy as the LLM's" do
    [ 20, 25, 30 ].each_with_index do |amount, i|
      create_transaction(account: @cash, category: @category, amount: amount, date: (i + 1).days.ago.to_date)
    end

    capture, = Capture.start!(user: @user, text: "coffee 25", parser: "device:apple_fm", operations: [
      expense_operation(account: @cash, category_id: @category.id, confidence: 0.9)
    ])

    assert capture.auto_saved?
    assert_equal "device:apple_fm", capture.parser
    assert_equal 1, capture.entry_ids.size

    low_confidence, = Capture.start!(user: @user, text: "coffee 25", parser: "device:apple_fm", operations: [
      expense_operation(account: @cash, category_id: @category.id, confidence: 0.5)
    ])
    assert low_confidence.draft?
  end

  test "a capture missing an operation the phone sent stays a draft" do
    [ 20, 25, 30 ].each_with_index do |amount, i|
      create_transaction(account: @cash, category: @category, amount: amount, date: (i + 1).days.ago.to_date)
    end

    capture, = Capture.start!(user: @user, text: "coffee 25 and a transfer", parser: "device:apple_fm", operations: [
      expense_operation(account: @cash, category_id: @category.id, confidence: 0.9),
      { "kind" => "transfer", "amount" => 10, "currency" => "USD", "account_id" => @cash.id, "to_account_id" => @foreign_account.id }
    ])

    assert capture.draft?, "the surviving expense alone would auto-save"
    assert_equal 1, capture.operations.size
    assert_empty capture.entry_ids
  end

  test "another family's ids never reach the capture" do
    capture, = Capture.start!(user: @user, text: "lunch 10", mode: "draft", parser: "device:rules", operations: [
      { "kind" => "expense", "amount" => 10, "currency" => "USD", "account_id" => @cash.id, "category_id" => @foreign_category.id, "confidence" => 0.9 },
      { "kind" => "transfer", "amount" => 10, "currency" => "USD", "account_id" => @cash.id, "to_account_id" => @foreign_account.id }
    ])

    assert_equal 1, capture.operations.size, "the transfer to a foreign account is dropped"
    assert_nil capture.operations.first["category_id"]
    assert_not_includes capture.operations.to_json, @foreign_account.id
    assert_not_includes capture.operations.to_json, @foreign_category.id
  end

  test "falls back to the server parse when none of the phone's operations survive" do
    server = stub_capture_parser(operations: [ expense_operation(account: @cash) ], parser: "server:llm")

    capture, = Capture.start!(user: @user, text: "lunch 10", mode: "draft", parser: "device:rules", operations: [
      { "kind" => "expense", "amount" => 10, "currency" => "EUR", "account_id" => @foreign_account.id },
      { "kind" => "expense", "amount" => -1, "currency" => "USD", "account_id" => @cash.id }
    ])

    assert_equal 1, server.calls.size
    assert_equal "server:llm", capture.parser
    assert_equal @cash.id, capture.operations.first["account_id"]
  end

  test "records which server parser parsed the capture" do
    Capture::LlmProviderChain.any_instance.stubs(:availability).returns(Ai::Availability.unavailable(:parse_capture, :not_configured))
    stubbed, = Capture.start!(user: @user, text: "coffee 25", mode: "draft")
    assert_equal "server:stub", stubbed.parser

    Capture::LlmProviderChain.any_instance.stubs(:availability).returns(Ai::Availability.available(:parse_capture))
    Capture::LlmProviderChain.any_instance.stubs(:parse_capture)
                             .returns(Provider::Response.new(success?: true, data: { "operations" => [] }, error: nil))

    parsed, = Capture.start!(user: @user, text: "coffee 25", mode: "draft")
    assert_equal "server:llm", parsed.parser
  end

  test "a retry with the same client_ref parses a failed capture with the phone's operations" do
    failed = create_capture(status: "failed", client_ref: "outbox-1")
    server = stub_capture_parser

    capture, created = Capture.start!(user: @user, text: "coffee 25", mode: "draft", client_ref: "outbox-1",
      parser: "device:rules", operations: [ expense_operation(account: @cash) ])

    assert_not created
    assert_equal failed.id, capture.id
    assert_empty server.calls
    assert_equal "device:rules", capture.parser
    assert capture.draft?
  end
end

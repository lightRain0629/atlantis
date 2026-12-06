# frozen_string_literal: true

require "test_helper"
require Rails.root.join("test/support/capture_test_helper").to_s

# Capture confirm → Counterparty::DebtRecorder → undo, with no stubs between them.
class CaptureDebtsTest < ActionDispatch::IntegrationTest
  include CaptureTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @cash = accounts(:depository)
    @user.api_keys.active.destroy_all
    @key = ApiKey.create!(user: @user, name: "Write", scopes: [ "read_write" ], source: "mobile", display_key: "test_rw_#{SecureRandom.hex(8)}")
  end

  test "borrowing from a new person creates their loan, confirms once and undoes" do
    capture = create_capture(operations: [ debt_operation("borrow", counterparty: { "id" => nil, "name" => "Aman" }, amount: "120") ])

    assert_difference [ "Counterparty.count", "Transfer.count" ], 1 do
      assert_difference "Account.count", 1 do
        post confirm_api_v1_capture_url(capture), headers: headers, as: :json
      end
    end
    assert_response :success
    entry_ids = response.parsed_body["entry_ids"]
    outflow, inflow = entry_ids.map { |id| Entry.find(id) }

    loan = outflow.account
    assert loan.loan?
    assert_equal @family.counterparties.find_by!(name: "Aman"), loan.counterparty
    assert_equal "USD", loan.currency
    assert_equal 120, outflow.amount
    assert_equal @cash, inflow.account
    assert_equal(-120, inflow.amount)
    assert_equal "capture:#{capture.id}:0", outflow.idempotency_key

    assert_no_difference [ "Entry.count", "Transfer.count", "Account.count" ] do
      post confirm_api_v1_capture_url(capture), headers: headers, as: :json
    end
    assert_equal entry_ids, response.parsed_body["entry_ids"]

    assert_difference "Entry.count", -2 do
      assert_difference "Transfer.count", -1 do
        post undo_api_v1_capture_url(capture), headers: headers, as: :json
      end
    end
    assert_response :success
    assert_equal "discarded", response.parsed_body["status"]
    assert loan.reload.persisted?
  end

  test "lending to a known person by id uses their receivable" do
    batyr = counterparties(:batyr)
    capture = create_capture(operations: [ debt_operation("lend", counterparty: { "id" => batyr.id, "name" => "Batyr" }, amount: "40") ])

    post confirm_api_v1_capture_url(capture), headers: headers, as: :json

    assert_response :success
    outflow, inflow = response.parsed_body["entry_ids"].map { |id| Entry.find(id) }
    assert_equal @cash, outflow.account
    assert inflow.account.other_asset?
    assert_equal batyr, inflow.account.counterparty
  end

  test "another family's counterparty is not found, from PATCH and confirm" do
    theirs = families(:empty).counterparties.create!(name: "Stranger")
    operation = debt_operation("borrow", counterparty: { "id" => theirs.id })
    capture = create_capture

    patch api_v1_capture_url(capture), params: { operations: [ operation ] }, headers: headers, as: :json
    assert_response :not_found
    assert_equal "not_found", response.parsed_body["error"]

    assert_no_difference "Entry.count" do
      post confirm_api_v1_capture_url(capture), params: { operations: [ operation ] }, headers: headers, as: :json
    end
    assert_response :not_found
  end

  test "a DebtRecorder error is a validation error and saves nothing" do
    # Paying from a person's own debt account is refused by the recorder, not by capture validation.
    loan = accounts(:loan)
    loan.update_columns(counterparty_id: counterparties(:batyr).id)
    capture = create_capture(operations: [ expense_operation, debt_operation("repay_debt", counterparty: { "name" => "Batyr" }, account: loan) ])

    assert_no_difference [ "Entry.count", "Transfer.count" ] do
      post confirm_api_v1_capture_url(capture), headers: headers, as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "validation_failed", response.parsed_body["error"]
    assert_equal [ "operations[1].record #{I18n.t("counterparty.debt_recorder.errors.debt_account")}" ], response.parsed_body["errors"]
  end

  private
    def headers
      { "X-Api-Key" => @key.display_key }
    end

    def debt_operation(kind, counterparty:, amount: "50", account: @cash)
      {
        "kind" => kind,
        "amount" => amount,
        "currency" => account.currency,
        "account_id" => account.id,
        "date" => Date.current.iso8601,
        "counterparty" => counterparty
      }
    end
end

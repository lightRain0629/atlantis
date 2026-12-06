require "test_helper"

class Counterparties::DebtsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @batyr = counterparties(:batyr)
    @cash = accounts(:depository)
    ensure_tailwind_build
  end

  test "new renders the form" do
    get new_counterparty_debt_url(@batyr)

    assert_response :success
    assert_select "form[action=?]", counterparty_debts_path(@batyr)
  end

  test "records a debt through the recorder" do
    assert_difference -> { Transfer.count }, 1 do
      post counterparty_debts_url(@batyr), params: { debt: {
        kind: "borrow", cash_account_id: @cash.id, amount: "120", currency: "USD", date: Date.current.iso8601, notes: "car", idempotency_key: "form-1"
      } }
    end

    assert_redirected_to counterparty_path(@batyr)
    loan = @batyr.payable_account("USD")
    assert_equal 120, loan.entries.find_by!(entryable_type: "Transaction").amount

    assert_no_difference -> { Transfer.count } do
      post counterparty_debts_url(@batyr), params: { debt: {
        kind: "borrow", cash_account_id: @cash.id, amount: "120", currency: "USD", date: Date.current.iso8601, idempotency_key: "form-1"
      } }
    end
  end

  test "re-renders with errors" do
    assert_no_difference -> { Transfer.count } do
      post counterparty_debts_url(@batyr), params: { debt: { kind: "lend", cash_account_id: @cash.id, amount: "0", currency: "USD", date: Date.current.iso8601 } }
    end

    assert_response :unprocessable_entity
  end

  test "asks for a rate when none is known" do
    post counterparty_debts_url(@batyr), params: { debt: { kind: "lend", cash_account_id: @cash.id, amount: "10", currency: "TMT", date: Date.current.iso8601 } }

    assert_response :unprocessable_entity
    assert_includes response.body, "no rate is known"
  end

  test "won't move money through an account the user can't write" do
    sign_in users(:family_member)

    assert_no_difference -> { Transfer.count } do
      post counterparty_debts_url(@batyr), params: { debt: { kind: "lend", cash_account_id: accounts(:credit_card).id, amount: "10", currency: "USD", date: Date.current.iso8601 } }
    end
    assert_response :unprocessable_entity
  end

  test "won't touch a debt account the user can't write" do
    Counterparty::DebtRecorder.new(family: @user.family).call(kind: "lend", account: @cash, counterparty: @batyr, amount: 5, currency: "USD", date: Date.current)
    @batyr.receivable_account("USD").account_shares.update_all(permission: "read_only")
    sign_in users(:family_member)

    assert_no_difference -> { Transfer.count } do
      post counterparty_debts_url(@batyr), params: { debt: { kind: "lend", cash_account_id: @cash.id, amount: "10", currency: "USD", date: Date.current.iso8601 } }
    end
    assert_response :unprocessable_entity
  end
end

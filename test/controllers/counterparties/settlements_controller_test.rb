require "test_helper"

class Counterparties::SettlementsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @batyr = counterparties(:batyr)
    @cash = accounts(:depository)
    ensure_tailwind_build

    Counterparty::DebtRecorder.new(family: @user.family).call(kind: "borrow", account: @cash, counterparty: @batyr, amount: 80, currency: "USD", date: 2.days.ago.to_date)
    @loan = @batyr.payable_account("USD")
  end

  test "new prefills the outstanding amount" do
    get new_counterparty_settlement_url(@batyr, currency: "USD")

    assert_response :success
    assert_select "input[name='debt[amount]'][value='80.00']"
    assert_select "input[type=hidden][name='debt[idempotency_key]']"
  end

  test "settles from cash" do
    post counterparty_settlements_url(@batyr, currency: "USD"), params: { debt: { cash_account_id: @cash.id, amount: "80", date: Date.current.iso8601 } }

    assert_redirected_to counterparty_path(@batyr)
    repayment = @loan.entries.where(entryable_type: "Transaction").order(:created_at).last
    assert_equal(-80, repayment.amount)
    assert_equal Date.current, repayment.date
  end

  test "a double submit settles once" do
    params = { debt: { cash_account_id: @cash.id, amount: "80", date: Date.current.iso8601, idempotency_key: "settle-form-1" } }

    assert_difference -> { Transfer.count }, 1 do
      2.times { post counterparty_settlements_url(@batyr, currency: "USD"), params: params }
    end
    assert_redirected_to counterparty_path(@batyr)
  end

  test "rejects more than is outstanding" do
    assert_no_difference -> { Transfer.count } do
      post counterparty_settlements_url(@batyr, currency: "USD"), params: { debt: { cash_account_id: @cash.id, amount: "300", date: Date.current.iso8601 } }
    end

    assert_response :unprocessable_entity
    assert_includes response.body, "can&#39;t be more than what&#39;s outstanding ($80.00)"
  end
end

require "test_helper"

class CounterpartiesControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @batyr = counterparties(:batyr)
    @cash = accounts(:depository)
    ensure_tailwind_build
  end

  test "index lists people with their net balance per currency" do
    Counterparty::DebtRecorder.new(family: @user.family).call(kind: "lend", account: @cash, counterparty: @batyr, amount: 30, currency: "USD", date: Date.current)
    @batyr.receivable_account("USD").update!(balance: 30)

    get counterparties_url

    assert_response :success
    assert_select "a[href=?]", counterparty_path(@batyr), text: "Batyr"
    assert_includes response.body, "Owes you $30.00"
  end

  test "index searches names and aliases" do
    get counterparties_url(q: "батыр")

    assert_response :success
    assert_select "a[href=?]", counterparty_path(@batyr)
    assert_select "a[href=?]", counterparty_path(counterparties(:arslan)), count: 0
  end

  test "show lists balances and history" do
    # Not synced yet: the page computes the balance from entries.
    Counterparty::DebtRecorder.new(family: @user.family).call(kind: "borrow", account: @cash, counterparty: @batyr, amount: 12, currency: "USD", date: Date.current, notes: "lunch")

    get counterparty_url(@batyr)

    assert_response :success
    assert_includes response.body, "You owe $12.00"
    assert_includes response.body, "Borrowed"
    assert_includes response.body, "lunch"
    assert_select "a[href=?]", new_counterparty_settlement_path(@batyr, currency: "USD")
  end

  test "show hides balances on accounts the user can't see" do
    Counterparty::DebtRecorder.new(family: @user.family).call(kind: "lend", account: @cash, counterparty: @batyr, amount: 30, currency: "USD", date: Date.current)
    receivable = @batyr.receivable_account("USD")
    receivable.update!(balance: 30)
    receivable.account_shares.destroy_all
    sign_in users(:family_member)

    get counterparty_url(@batyr)

    assert_response :success
    assert_not_includes response.body, "Owes you $30.00"
  end

  test "creates, updates and deletes a person" do
    assert_difference -> { Counterparty.count }, 1 do
      post counterparties_url, params: { counterparty: { name: "Merdan", aliases_text: "Мердан, Merdo", notes: "neighbour" } }
    end
    merdan = Counterparty.find_by!(name: "Merdan")
    assert_redirected_to counterparty_path(merdan)
    assert_equal %w[Мердан Merdo], merdan.aliases

    patch counterparty_url(merdan), params: { counterparty: { name: "Merdan B." } }
    assert_equal "Merdan B.", merdan.reload.name

    assert_difference -> { Counterparty.count }, -1 do
      delete counterparty_url(merdan)
    end
    assert_redirected_to counterparties_path
  end

  test "rejects a duplicate name" do
    assert_no_difference -> { Counterparty.count } do
      post counterparties_url, params: { counterparty: { name: "BATYR" } }
    end
    assert_response :unprocessable_entity
  end

  test "keeps a person who still has debt accounts" do
    Counterparty::DebtRecorder.new(family: @user.family).call(kind: "lend", account: @cash, counterparty: @batyr, amount: 1, currency: "USD", date: Date.current)

    assert_no_difference -> { Counterparty.count } do
      delete counterparty_url(@batyr)
    end
    assert_redirected_to counterparty_path(@batyr)
  end

  test "people from another family are not found" do
    stranger = families(:empty).counterparties.create!(name: "Stranger")

    get counterparty_url(stranger)

    assert_response :not_found
  end

  test "guests can look but not change" do
    users(:family_member).update!(role: "guest")
    sign_in users(:family_member)

    get counterparties_url
    assert_response :success

    assert_no_difference -> { Counterparty.count } do
      post counterparties_url, params: { counterparty: { name: "Merdan" } }
    end
  end
end

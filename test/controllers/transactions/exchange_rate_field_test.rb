require "test_helper"

# The transaction drawer's own-rate field (transactions/_exchange_rate).
class Transactions::ExchangeRateFieldTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @account = @user.family.accounts.create!(name: "Cash TMT", owner: @user, currency: "TMT", balance: 0, accountable: Depository.new)
    @entry = @account.entries.create!(name: "Market", date: Date.current, amount: 10, currency: "USD",
                                      entryable: Transaction.new(exchange_rate: 19.8))
  end

  test "the drawer shows the rate of a transaction in another currency than its account" do
    get transaction_url(@entry), headers: { "Turbo-Frame" => "drawer" }

    assert_response :success
    assert_select "input[name='entry[entryable_attributes][exchange_rate]'][value='19.8']"
    assert_select "label", text: I18n.t("transactions.exchange_rate.label", from: "USD", to: "TMT")
  end

  test "the drawer has no rate for a transaction in its account's currency" do
    @entry.update!(currency: "TMT")

    get transaction_url(@entry), headers: { "Turbo-Frame" => "drawer" }

    assert_response :success
    assert_select "input[name='entry[entryable_attributes][exchange_rate]']", count: 0
  end

  test "editing the rate saves it and syncs the account" do
    Entry.any_instance.expects(:sync_account_later).once

    patch transaction_url(@entry), params: { entry: { entryable_attributes: { id: @entry.entryable_id, exchange_rate: "20" } } }

    assert_equal 20, Transaction::StoredRate.rate_for(@entry.transaction.reload)
  end

  test "clearing the rate goes back to the rate table" do
    patch transaction_url(@entry), params: { entry: { entryable_attributes: { id: @entry.entryable_id, exchange_rate: "" } } }

    assert_nil Transaction::StoredRate.rate_for(@entry.transaction.reload)
  end

  test "an invalid rate is refused" do
    patch transaction_url(@entry), params: { entry: { entryable_attributes: { id: @entry.entryable_id, exchange_rate: "-1" } } }

    assert_equal 19.8, @entry.transaction.reload.exchange_rate
  end

  test "a currency change brings the rate field in or takes it out" do
    patch transaction_url(@entry), params: { entry: { currency: "TMT" } }, as: :turbo_stream

    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", dom_id(@entry, :exchange_rate) do
      assert_select "template input[name='entry[entryable_attributes][exchange_rate]']", count: 0
    end

    patch transaction_url(@entry), params: { entry: { currency: "USD" } }, as: :turbo_stream

    assert_select "turbo-stream[action=replace][target=?]", dom_id(@entry, :exchange_rate) do
      assert_select "template label", text: I18n.t("transactions.exchange_rate.label", from: "USD", to: "TMT")
    end
  end

  test "a member who may only annotate cannot change the rate" do
    member = users(:family_member)
    @account.account_shares.create!(user: member, permission: "read_write", include_in_finances: true)
    sign_in member

    get transaction_url(@entry), headers: { "Turbo-Frame" => "drawer" }
    assert_select "input[name='entry[entryable_attributes][exchange_rate]'][disabled]"

    patch transaction_url(@entry), params: { entry: { entryable_attributes: { id: @entry.entryable_id, exchange_rate: "25" } } }
    assert_equal 19.8, @entry.transaction.reload.exchange_rate
  end
end

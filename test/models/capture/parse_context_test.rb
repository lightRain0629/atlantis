require "test_helper"

class Capture::ParseContextTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @account = accounts(:depository)
    @food = categories(:food_and_drink)
    @context = Capture::ParseContext.new(family: @family, user: @user)
  end

  test "history lists recent names, most frequent first, with the category and account they most often went to" do
    fixture_names = @context.history.map { |row| row[:name] }
    3.times { |i| create_transaction(name: "Coffee", category: @food, date: i.days.ago.to_date) }
    create_transaction(name: "coffee", category: nil, date: 1.day.ago.to_date)
    create_transaction(name: "Taxi", date: 2.days.ago.to_date)
    create_transaction(name: "Old", date: 100.days.ago.to_date)
    create_transaction(name: "Moved", kind: "funds_movement")
    families(:empty).accounts.create!(name: "Theirs", accountable: Depository.new, balance: 0, currency: "USD")
                    .then { |theirs| create_transaction(account: theirs, name: "Theirs") }

    history = Capture::ParseContext.new(family: @family, user: @user).history

    assert_equal [ "Coffee", "Taxi" ], history.map { |row| row[:name] } - fixture_names
    coffee = history.first
    assert_equal [ @food.id, @account.id, 3, Date.current.iso8601 ], coffee.values_at(:category_id, :account_id, :count, :last_used)
  end

  test "only accounts the person can record into are offered or accepted" do
    member = users(:family_member)
    context = Capture::ParseContext.new(family: @family, user: member)

    assert_includes context.accounts, accounts(:depository), "shared with full control"
    assert_not_includes context.accounts, accounts(:credit_card), "shared read only"

    sanitizer = Capture::OperationSanitizer.new(context)
    read_only = { "kind" => "expense", "amount" => 5, "currency" => "USD", "account_id" => accounts(:credit_card).id }
    assert_not_equal accounts(:credit_card).id, sanitizer.operation(read_only)&.dig("account_id")
  end

  test "people carry what is still open with them, per currency, from accounts the person can see" do
    batyr = counterparties(:batyr)
    create_debt_account(batyr, "OtherAsset", "USD", 18)
    create_debt_account(batyr, "Loan", "TMT", 120)
    create_debt_account(batyr, "OtherAsset", "EUR", 0)
    create_debt_account(batyr, "OtherAsset", "GBP", 7, owner: users(:family_member)).account_shares.where(user: @user).destroy_all

    row = @context.to_h[:counterparties].find { |c| c[:name] == "Batyr" }

    assert_equal [ { currency: "TMT", direction: "i_owe", amount: "120.0" }, { currency: "USD", direction: "owes_me", amount: "18.0" } ], row[:open_debts]
    assert_not @context.to_h[:counterparties].find { |c| c[:name] == "Arslan" }.key?(:open_debts)
  end

  test "the device payload adds history to the LLM's context" do
    assert_equal @context.to_h, @context.for_device.except(:history)
    assert_equal @context.history, @context.for_device[:history]
  end

  test "version follows the content" do
    version = @context.version
    assert_equal version, Capture::ParseContext.new(family: @family, user: @user).version

    @family.categories.create!(name: "Pets")
    assert_not_equal version, Capture::ParseContext.new(family: @family, user: @user).version
  end

  test "tied data gives the same version on every build" do
    pets = @family.categories.create!(name: "Pets")
    twin = @family.accounts.create!(name: accounts(:depository).name, accountable: Depository.new, balance: 0, currency: "USD")
    [ accounts(:depository), twin ].each do |account|
      create_transaction(account: account, name: "Vet", category: pets)
      create_transaction(account: account, name: "Vet", category: nil)
    end
    ManualExchangeRate.create!(from_currency: "USD", to_currency: "TMT", date: Date.current, rate: 19.8)
    ManualExchangeRate.create!(from_currency: "EUR", to_currency: "TMT", date: Date.current, rate: 21.5)

    versions = 5.times.map { Capture::ParseContext.new(family: @family, user: @user).version }

    assert_equal 1, versions.uniq.size
    context = Capture::ParseContext.new(family: @family, user: @user)
    same_name = context.accounts.select { |account| account.name == twin.name }
    assert_equal same_name.map(&:id).sort, same_name.map(&:id), "accounts with the same name are ordered by id"
    vet = context.history.find { |row| row[:name] == "Vet" }
    assert_equal [ pets.id, [ accounts(:depository).id, twin.id ].min ], vet.values_at(:category_id, :account_id),
                 "a tie prefers the categorized row, then the first account"
  end

  test "a currency held only outside depository accounts still gets an everyday account" do
    usdt = @family.accounts.create!(name: "Exchange", accountable: Crypto.new, balance: 0, currency: "USDT", owner: @user)

    context = Capture::ParseContext.new(family: @family, user: @user)

    assert_equal usdt, context.everyday_account_for("USDT")
    assert context.to_h[:accounts].find { |row| row[:id] == usdt.id }[:everyday]
  end

  test "each history row carries its latest amount, currency and direction" do
    create_transaction(name: "Coffee", amount: 20, date: 3.days.ago.to_date)
    create_transaction(name: "Coffee", amount: 25, date: 1.day.ago.to_date)
    create_transaction(name: "Salary", amount: -1000, date: 2.days.ago.to_date)

    history = Capture::ParseContext.new(family: @family, user: @user).history.index_by { |row| row[:name] }

    assert_equal [ "expense", "25.0", @account.currency ], history["Coffee"].values_at(:kind, :amount, :currency)
    assert_equal [ "income", "1000.0" ], history["Salary"].values_at(:kind, :amount)
  end

  private
    def create_debt_account(counterparty, accountable_type, currency, balance, owner: @user)
      Account.create_and_sync(
        { family: @family, owner: owner, counterparty: counterparty, name: counterparty.debt_account_name(accountable_type, currency),
          balance: balance, currency: currency, accountable_type: accountable_type,
          accountable_attributes: accountable_type == "Loan" ? { subtype: "other" } : {} },
        skip_initial_sync: true
      )
    end
end

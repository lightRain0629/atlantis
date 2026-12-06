require "test_helper"
require Rails.root.join("test/support/capture_test_helper").to_s

class Capture::AutoSavePolicyTest < ActiveSupport::TestCase
  include CaptureTestHelper
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @account = @user.family.accounts.create!(name: "Cash (USD)", accountable: Depository.new, balance: 0, currency: "USD")
    @category = categories(:food_and_drink)
    [ 20, 25, 30 ].each_with_index do |amount, i|
      create_transaction(account: @account, category: @category, amount: amount, date: (i + 1).days.ago.to_date)
    end
  end

  test "recurring_match counts similar entries and checks the amount against their median" do
    match = policy_for(operation).recurring_match(Capture::Operation.new(operation, index: 0))

    assert_equal({ "matched" => true, "similar_count" => 3, "pattern" => "Food & Drink · Cash (USD) · 20–30 USD" }, match)
  end

  test "recurring_match ignores other categories, income, old entries and other currencies" do
    create_transaction(account: @account, category: categories(:income), amount: 25)
    create_transaction(account: @account, category: @category, amount: -25)
    create_transaction(account: @account, category: @category, amount: 25, date: 100.days.ago.to_date)
    create_transaction(account: @account, category: @category, amount: 25, currency: "EUR")

    match = policy_for(operation).recurring_match(Capture::Operation.new(operation, index: 0))

    assert_equal 3, match["similar_count"]
  end

  test "recurring_match needs three entries and an amount within half the median" do
    far = operation("amount" => "38")
    assert_not policy_for(far).recurring_match(Capture::Operation.new(far, index: 0))["matched"]

    near = operation("amount" => "37")
    assert policy_for(near).recurring_match(Capture::Operation.new(near, index: 0))["matched"]

    Entry.where(account: @account).order(:date).first.destroy!
    assert_not policy_for(operation).recurring_match(Capture::Operation.new(operation, index: 0))["matched"]
  end

  test "start! auto-saves a confident, recurring, small expense" do
    stub_capture_parser(operations: [ operation ])

    capture, = Capture.start!(user: @user, text: "coffee 25")

    assert capture.auto_saved?
    assert capture.auto_saved_at.present?
    assert_equal 1, capture.entry_ids.size
    assert_equal "capture:#{capture.id}:0", Entry.find(capture.entry_ids.first).idempotency_key
    assert_match(/\ASaved: /, capture.speech)
  end

  test "auto-saves only when every condition holds" do
    assert auto_save?(operations: [ operation ])

    assert_not auto_save?(operations: [ operation ], mode: "draft")
    assert_not auto_save?(operations: [ operation ], questions: [ { "id" => "q1", "text" => "?" } ])
    assert_not auto_save?(operations: [])
    assert_not auto_save?(operations: [ operation("confidence" => 0.84) ])
    assert_not auto_save?(operations: [ operation("confidence" => nil) ])
    assert_not auto_save?(operations: [ operation("amount" => "60") ])
    assert_not auto_save?(operations: [ operation, transfer_operation ])
    assert_not auto_save?(operations: [ operation("category_id" => nil) ])
  end

  test "amount limits per currency" do
    tmt = @user.family.accounts.create!(name: "Cash (TMT)", accountable: Depository.new, balance: 0, currency: "TMT")
    [ 400, 450, 500 ].each { |amount| create_transaction(account: tmt, category: @category, amount: amount, currency: "TMT") }

    assert auto_save?(operations: [ operation("account_id" => tmt.id, "currency" => "TMT", "amount" => "500") ])
    assert_not auto_save?(operations: [ operation("account_id" => tmt.id, "currency" => "TMT", "amount" => "501") ])
  end

  test "the fee counts towards the amount limit" do
    assert auto_save?(operations: [ operation("amount" => "30", "fee" => { "amount" => "20", "currency" => "USD" }) ])
    assert_not auto_save?(operations: [ operation("amount" => "30", "fee" => { "amount" => "20.01", "currency" => "USD" }) ])

    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD", date: Date.current, rate: 2)
    assert_not auto_save?(operations: [ operation("amount" => "30", "fee" => { "amount" => "11", "currency" => "EUR" }) ])
    assert_not auto_save?(operations: [ operation("amount" => "30", "fee" => { "amount" => "1", "currency" => "GBP" }) ])
  end

  test "other currencies are compared with the USD limit after conversion" do
    eur = @user.family.accounts.create!(name: "Euro", accountable: Depository.new, balance: 0, currency: "EUR")
    [ 40, 45, 50 ].each { |amount| create_transaction(account: eur, category: @category, amount: amount, currency: "EUR") }
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD", date: Date.current, rate: 1.1)

    assert auto_save?(operations: [ operation("account_id" => eur.id, "currency" => "EUR", "amount" => "45") ])
    assert_not auto_save?(operations: [ operation("account_id" => eur.id, "currency" => "EUR", "amount" => "46") ])
  end

  test "the user setting defaults to on for admins and off for members" do
    member = users(:family_member)

    assert Capture::AutoSavePolicy.user_enabled?(@user)
    assert_not Capture::AutoSavePolicy.user_enabled?(member)

    member.update!(preferences: member.preferences.merge("capture_auto_save" => true))
    @user.update!(preferences: @user.preferences.merge("capture_auto_save" => false))

    assert Capture::AutoSavePolicy.user_enabled?(member)
    assert_not Capture::AutoSavePolicy.user_enabled?(@user)
    assert_not auto_save?(operations: [ operation ])
  end

  private
    def operation(overrides = {})
      expense_operation(account: @account, category_id: @category.id, confidence: 0.9).merge(overrides)
    end

    def policy_for(op)
      Capture::AutoSavePolicy.new(create_capture(operations: [ op ]))
    end

    def auto_save?(operations:, mode: "auto", questions: [])
      Capture::AutoSavePolicy.new(create_capture(user: @user.reload, operations: operations, mode: mode, questions: questions)).auto_save?
    end
end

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
end

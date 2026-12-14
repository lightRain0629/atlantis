require "test_helper"

class Capture::LlmParserTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @checking = accounts(:depository)
    @cash_tmt = @family.accounts.create_and_sync(
      { name: "Cash (TMT)", balance: 0, currency: "TMT", accountable_type: "Depository", owner: @user },
      skip_initial_sync: true
    )
    @food = categories(:food_and_drink)
    Capture::LlmProviderChain.any_instance.stubs(:availability).returns(Ai::Availability.available(:parse_capture))
  end

  test "returns the stub parser's empty draft without asking the model when AI is unavailable" do
    Capture::LlmProviderChain.any_instance.stubs(:availability).returns(Ai::Availability.unavailable(:parse_capture, :not_configured))
    Capture::LlmProviderChain.any_instance.expects(:parse_capture).never

    assert_equal({ operations: [], questions: [], speech: nil }, parse("coffee 25 manat"))
  end

  test "raises QuotaExceededError with the reset time when the family spent its daily quota" do
    @family.update!(timezone: "Asia/Ashgabat")
    Capture::LlmProviderChain.any_instance.stubs(:availability).returns(Ai::Availability.unavailable(:parse_capture, :quota_exceeded))
    Capture::LlmProviderChain.any_instance.expects(:parse_capture).never

    travel_to Time.utc(2026, 12, 7, 10, 0) do
      error = assert_raises(Capture::QuotaExceededError) { parse("coffee 25 manat") }

      assert_equal "quota_exceeded", error.code
      assert_equal Time.utc(2026, 12, 7, 19, 0), error.resets_at
    end
  end

  test "resolves ids, names and the placeholder forms small models copy from the prompt" do
    stub_provider("operations" => [
      { "kind" => "expense", "amount" => "12,50", "currency" => "usd",
        "account_id" => "<everyday USD account>", "category_id" => "<Food & Drink>", "name" => "Lunch", "confidence" => 0.9 },
      { "kind" => "income", "amount" => 300, "currency" => "TMT", "account_id" => @cash_tmt.id,
        "category_id" => "unknown", "name" => "<unknown>", "confidence" => 2 }
    ])

    expense, income = parse("lunch 12.50 dollars, got 300 manat").fetch(:operations)

    assert_equal @checking.id, expense["account_id"]
    assert_equal @food.id, expense["category_id"]
    assert_equal "12.5", expense["amount"]
    assert_equal "USD", expense["currency"]
    assert_equal @cash_tmt.id, income["account_id"]
    assert_nil income["category_id"]
    assert_nil income["name"]
    assert_equal 1.0, income["confidence"], "confidence clamps into 0..1"
  end

  test "moves spending to the everyday account in its currency unless the person named the account" do
    stub_provider("operations" => [
      { "kind" => "expense", "amount" => 25, "currency" => "TMT", "account_id" => @checking.id, "confidence" => 0.9 }
    ])
    assert_equal @cash_tmt.id, parse("coffee 25 manat").dig(:operations, 0, "account_id")

    assert_equal @checking.id, parse("coffee 25 manat from checking account").dig(:operations, 0, "account_id")
    assert_equal @checking.id, parse("coffee 25 manat from checkingacc").dig(:operations, 0, "account_id"), "the start of the name, at least half of it"
    assert_equal @cash_tmt.id, parse("check: coffee 25 manat").dig(:operations, 0, "account_id"), "an everyday word that only starts the name"
    assert_equal @cash_tmt.id, parse("coffee 25 manat at the checkout").dig(:operations, 0, "account_id"), "a longer word isn't the name"
  end

  test "drops operations it cannot trust and fields a kind has no use for" do
    other_family_account = Account.where.not(family: @family).first
    stub_provider("operations" => [
      { "kind" => "teleport", "amount" => 5, "currency" => "USD", "account_id" => @checking.id },
      { "kind" => "expense", "amount" => -5, "currency" => "USD", "account_id" => @checking.id },
      { "kind" => "transfer", "amount" => 5, "currency" => "USD", "account_id" => @checking.id, "to_account_id" => other_family_account&.id },
      { "kind" => "exchange", "amount" => 5, "currency" => "TMT", "account_id" => @checking.id, "to_account_id" => @cash_tmt.id },
      { "kind" => "borrow", "amount" => 120, "currency" => "TMT", "account_id" => "<everyday TMT account>",
        "counterparty" => "Merdan", "category_id" => @food.id, "fee" => { "amount" => 1 }, "date" => "2999-01-01", "confidence" => 0.9 }
    ])

    operations = parse("borrowed 120 manat from Merdan").fetch(:operations)

    assert_equal 1, operations.size, "unknown kind, negative amount, foreign account and an exchange of money its source doesn't hold, without a rate, are dropped"
    borrow = operations.first
    assert_equal({ "name" => "Merdan" }, borrow["counterparty"], "a new person is passed by name")
    assert_equal @cash_tmt.id, borrow["account_id"]
    assert_not borrow.key?("category_id")
    assert_not borrow.key?("fee")
    assert_equal Time.current.in_time_zone(@family.timezone.presence || "UTC").to_date.iso8601, borrow["date"], "an impossible date falls back to today"
  end

  test "links a person the family already tracks, by name or alias" do
    known = @family.counterparties.create!(name: "Gulnara", aliases: [ "Gula" ])
    stub_provider("operations" => [
      { "kind" => "lend", "amount" => 50, "currency" => "USD", "account_id" => @checking.id, "counterparty" => "gula", "confidence" => 0.9 }
    ])

    assert_equal({ "id" => known.id, "name" => "Gulnara" }, parse("lent 50 dollars to Gula").dig(:operations, 0, "counterparty"))
  end

  test "keeps questions only while something is unclear, and drops questions that aren't questions" do
    stub_provider(
      "operations" => [],
      "questions" => [ { "text" => "Was the 100 USDT to A a payment or a loan?", "options" => [ "Payment", "Loan" ] }, { "text" => "confidence" } ]
    )
    assert_equal [ "Was the 100 USDT to A a payment or a loan?" ], parse("sent 100 usdt to A").fetch(:questions).map { |q| q["text"] }

    stub_provider(
      "operations" => [ { "kind" => "expense", "amount" => 25, "currency" => "TMT", "account_id" => @cash_tmt.id, "confidence" => 0.95 } ],
      "questions" => [ { "text" => "Who is the counterparty for this?" } ]
    )
    assert_empty parse("coffee 25 manat").fetch(:questions)
  end

  test "a confident cross-currency transfer without a rate still asks how much arrived" do
    ExchangeRate.stubs(:find_or_fetch_rate).returns(nil)
    stub_provider(
      "operations" => [ { "kind" => "transfer", "amount" => 15, "currency" => "USD", "account_id" => @checking.id,
                          "to_account_id" => @cash_tmt.id, "confidence" => 0.95 } ],
      "questions" => [ { "text" => "Which account did the money come from?" } ]
    )

    result = parse("15 usd from checking to cash")

    assert_equal "exchange", result.dig(:operations, 0, "kind")
    assert_equal [ "How much arrived in Cash (TMT)?", "Which account did the money come from?" ], result[:questions].map { |q| q["text"] }
    assert_equal 0, result.dig(:questions, 0, "operation_index")
  end

  test "raises when the provider fails" do
    provider = Object.new
    provider.define_singleton_method(:parse_capture) do |**|
      Provider::Response.new(success?: false, data: nil, error: StandardError.new("down"))
    end
    use_platform_provider(provider)

    assert_raises(Capture::Error) { parse("coffee 25 manat") }
  end

  test "sends the answers to earlier questions with the context" do
    received = nil
    provider = Object.new
    provider.define_singleton_method(:parse_capture) do |**kwargs|
      received = kwargs
      Provider::Response.new(success?: true, data: { "operations" => [] }, error: nil)
    end
    use_platform_provider(provider)

    capture = build_capture("sent 100 usdt to A")
    capture.questions = [ { "id" => "q1", "text" => "Payment or loan?" } ]
    capture.answers = [ { "question_id" => "q1", "text" => "Loan" } ]
    Capture::LlmParser.new.call(capture)

    assert_equal [ { question: "Payment or loan?", answer: "Loan" } ], received[:conversation]
    assert_includes received[:context][:accounts].map { |a| a[:name] }, "Cash (TMT)"
    assert received[:context][:accounts].find { |a| a[:id] == @cash_tmt.id }[:everyday]
  end

  private
    def build_capture(text)
      Capture.new(family: @family, user: @user, input_text: text, source: "api", mode: "draft")
    end

    def parse(text)
      Capture::LlmParser.new.call(build_capture(text))
    end

    def stub_provider(data)
      provider = Object.new
      provider.define_singleton_method(:parse_capture) do |**|
        Provider::Response.new(success?: true, data: data, error: nil)
      end
      use_platform_provider(provider)
    end

    # The platform's one parse_capture route, served by `provider`.
    def use_platform_provider(provider)
      use_ai_routes(parse_capture: %w[openai/gpt-4.1-mini])
      Provider::Openai.stubs(:new).returns(provider)
    end
end

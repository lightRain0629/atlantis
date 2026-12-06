# Helpers for capture tests: a fake parser in place of the LLM one, and
# operation hashes in the contract's shape.
module CaptureTestHelper
  class FakeParser
    attr_reader :calls

    # Each call returns the next result; the last one repeats.
    def initialize(*results)
      @results = results.presence || [ {} ]
      @calls = []
    end

    def call(capture)
      @calls << capture
      result = @results.size > 1 ? @results.shift : @results.first
      { operations: [], questions: [], speech: nil }.merge(result)
    end
  end

  def stub_capture_parser(*results)
    FakeParser.new(*results).tap { |parser| Capture.stubs(:parser).returns(parser) }
  end

  def expense_operation(account: accounts(:depository), **overrides)
    {
      "kind" => "expense",
      "amount" => "25.00",
      "currency" => account.currency,
      "account_id" => account.id,
      "name" => "Coffee",
      "date" => Date.current.iso8601,
      "confidence" => 0.95
    }.merge(overrides.stringify_keys)
  end

  def transfer_operation(from: accounts(:depository), to: accounts(:investment), **overrides)
    {
      "kind" => "transfer",
      "amount" => "100.00",
      "currency" => from.currency,
      "account_id" => from.id,
      "to_account_id" => to.id,
      "date" => Date.current.iso8601
    }.merge(overrides.stringify_keys)
  end

  def create_capture(user: users(:family_admin), operations: [], questions: [], status: "draft", **attributes)
    Capture.create!(
      family: user.family,
      user: user,
      input_text: "test input",
      operations: operations,
      questions: questions,
      status: status,
      **attributes
    )
  end
end

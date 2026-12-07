require "test_helper"

class Provider::Openai::CaptureParserTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @provider = Provider::Openai.new("test-token", model: "gpt-4.1-mini")
  end

  test "reports what kind of failure it was, so a capture can move to the next route" do
    {
      Faraday::ServerError.new("the server responded with status 503", { status: 503, body: "{}" }) => :upstream,
      Faraday::TimeoutError.new("execution expired") => :timeout,
      Faraday::ConnectionFailed.new("Failed to open TCP connection") => :unreachable,
      Faraday::UnauthorizedError.new("the server responded with status 401", { status: 401, body: "{}" }) => :unauthorized
    }.each do |error, code|
      OpenAI::Client.any_instance.stubs(:chat).raises(error)

      response = @provider.parse_capture(text: "coffee 25", family: @family)

      assert_not response.success?
      assert_kind_of Provider::Openai::Error, response.error
      assert_equal code, response.error.failure_code, error.class.name
    end
  end

  test "an answer that isn't JSON is no outage" do
    OpenAI::Client.any_instance.stubs(:chat).returns("choices" => [ { "message" => { "content" => "no idea" } } ])

    assert_nil @provider.parse_capture(text: "coffee 25", family: @family).error.failure_code
  end

  test "records usage for a model with no known price" do
    provider = Provider::Openai.new("test-token", uri_base: "http://localhost:11434/v1", model: "qwen3.5:4b")
    OpenAI::Client.any_instance.stubs(:chat).returns(
      "choices" => [ { "message" => { "content" => { operations: [], questions: [] }.to_json } } ],
      "usage" => { "prompt_tokens" => 10, "completion_tokens" => 2, "total_tokens" => 12 }
    )

    assert_difference -> { @family.llm_usages.count }, 1 do
      provider.parse_capture(text: "coffee 25", family: @family)
    end
    usage = @family.llm_usages.order(:created_at).last
    assert_equal 12, usage.total_tokens
    assert_nil usage.estimated_cost
  end

  test "records the operation and question counts on the usage row" do
    OpenAI::Client.any_instance.stubs(:chat).returns(
      "choices" => [ { "message" => { "content" => { operations: [ {} ], questions: [] }.to_json } } ],
      "usage" => { "prompt_tokens" => 10, "completion_tokens" => 2, "total_tokens" => 12 }
    )

    @provider.parse_capture(text: "coffee 25", family: @family)

    metadata = @family.llm_usages.order(:created_at).last.metadata
    assert_equal({ "operation_count" => 1, "question_count" => 0 }, metadata)
  end
end

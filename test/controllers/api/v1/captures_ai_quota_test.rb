# frozen_string_literal: true

require "test_helper"
require Rails.root.join("test/support/capture_test_helper").to_s

# The capture API while the family is limited by its daily AI quota (Ai::Quota).
class Api::V1::CapturesAiQuotaTest < ActionDispatch::IntegrationTest
  include CaptureTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @family.update!(timezone: "Asia/Ashgabat") # UTC+5
    @user.api_keys.active.destroy_all
    @write_key = ApiKey.create!(user: @user, name: "Write", scopes: [ "read_write" ], source: "mobile", display_key: "test_rw_#{SecureRandom.hex(8)}")
    use_ai_routes(parse_capture: %w[openai/gpt-4.1-mini])
    Setting.ai_daily_free_tokens = 1_000
  end

  teardown do
    Setting.ai_daily_free_tokens = nil
  end

  test "create over the quota returns a failed capture with quota_exceeded and when it resets" do
    travel_to Time.utc(2026, 12, 7, 10, 0) do
      use_tokens(1_200)

      post api_v1_captures_url, params: { text: "coffee 25", locale: "en" }, headers: api_headers(@write_key), as: :json

      assert_response :created
      body = response.parsed_body
      assert_equal "failed", body["status"]
      assert_equal({ "code" => "quota_exceeded", "message" => I18n.t("captures.errors.quota_exceeded", locale: :en),
                     "resets_at" => "2026-12-07T19:00:00Z" }, body["error"])
      assert_equal [], body["operations"]
      assert_equal "0", response.headers["X-Ai-Quota-Remaining"]
      assert_equal "2026-12-07T19:00:00Z", response.headers["X-Ai-Quota-Reset"]
    end
  end

  test "answer over the quota returns the capture failed with quota_exceeded and nothing left to answer" do
    capture = captures(:draft)
    capture.update!(status: "needs_input", questions: [ { "id" => "q1", "text" => "Lent or paid?", "options" => [] } ])
    assert capture.operations.any?
    use_tokens(1_000)

    post answer_api_v1_capture_url(capture), params: { answers: [ { question_id: "q1", text: "Lent" } ] }, headers: api_headers(@write_key), as: :json

    assert_response :ok
    body = response.parsed_body
    assert_equal "failed", body["status"]
    assert_equal "quota_exceeded", body.dig("error", "code")
    assert_equal [], body["questions"]
    assert_equal [], body["operations"]
    assert_equal [ { "question_id" => "q1", "text" => "Lent" } ], capture.reload.answers
  end

  test "capture responses carry the remaining quota" do
    stub_capture_parser(operations: [ expense_operation ])
    use_tokens(300)

    post api_v1_captures_url, params: { text: "coffee 25", mode: "draft" }, headers: api_headers(@write_key), as: :json

    assert_response :created
    assert_nil response.parsed_body["error"]
    assert_equal "700", response.headers["X-Ai-Quota-Remaining"]
    assert_equal Ai::Quota.new(@family).resets_at.utc.iso8601, response.headers["X-Ai-Quota-Reset"]

    get api_v1_captures_url, headers: api_headers(@write_key)
    assert_equal "700", response.headers["X-Ai-Quota-Remaining"]

    capture = captures(:draft)
    capture.update!(status: "needs_input", questions: [ { "id" => "q1", "text" => "Lent or paid?", "options" => [] } ])
    post confirm_api_v1_capture_url(capture), headers: api_headers(@write_key), as: :json
    assert_response :conflict
    assert_equal "700", response.headers["X-Ai-Quota-Remaining"]
  end

  test "the headers count the usage a parse wrote during the same request" do
    family = @family
    parser = Object.new
    parser.define_singleton_method(:call) do |_capture|
      LlmUsage.create!(family: family, provider: "openai", model: "gpt-4.1-mini", operation: "parse_capture",
                       prompt_tokens: 200, completion_tokens: 0, total_tokens: 200)
      { operations: [], questions: [] }
    end
    Capture.stubs(:parser).returns(parser)
    use_tokens(300)

    post api_v1_captures_url, params: { text: "coffee 25", mode: "draft" }, headers: api_headers(@write_key), as: :json

    assert_response :created
    assert_equal "500", response.headers["X-Ai-Quota-Remaining"]
  end

  test "responses a before_action or rescue_from ended carry the quota too" do
    use_tokens(300)
    read_key = ApiKey.create!(user: @user, name: "Read", scopes: [ "read" ], source: "web", display_key: "test_ro_#{SecureRandom.hex(8)}")

    get api_v1_capture_url(SecureRandom.uuid), headers: api_headers(@write_key)
    assert_response :not_found
    assert_equal "700", response.headers["X-Ai-Quota-Remaining"]
    assert_equal Ai::Quota.new(@family).resets_at.utc.iso8601, response.headers["X-Ai-Quota-Reset"]

    post confirm_api_v1_capture_url(captures(:draft)), headers: api_headers(read_key), as: :json
    assert_response :forbidden
    assert_equal "700", response.headers["X-Ai-Quota-Remaining"]

    get context_api_v1_captures_url, headers: api_headers(@write_key)
    etag = response.headers["ETag"]
    get context_api_v1_captures_url, headers: api_headers(@write_key).merge("If-None-Match" => etag)
    assert_response :not_modified
    assert_equal "700", response.headers["X-Ai-Quota-Remaining"]

    get api_v1_captures_url, headers: { "X-Api-Key" => "invalid" }
    assert_response :unauthorized
    assert_nil response.headers["X-Ai-Quota-Remaining"]
  end

  test "a parse failure still reads parse_failed" do
    stub_capture_parser
    Capture.parser.stubs(:call).raises(StandardError, "model down")

    post api_v1_captures_url, params: { text: "coffee 25" }, headers: api_headers(@write_key), as: :json

    assert_equal({ "code" => "parse_failed", "message" => Capture::ParseFailedError.new.message }, response.parsed_body["error"])
  end

  test "an unlimited family gets no quota headers" do
    stub_capture_parser
    @user.update!(role: :super_admin)

    post api_v1_captures_url, params: { text: "coffee 25" }, headers: api_headers(@write_key), as: :json

    assert_response :created
    assert_nil response.headers["X-Ai-Quota-Remaining"]
    assert_nil response.headers["X-Ai-Quota-Reset"]
  end

  private
    def use_tokens(tokens)
      LlmUsage.create!(family: @family, provider: "openai", model: "gpt-4.1-mini", operation: "parse_capture",
                       prompt_tokens: tokens, completion_tokens: 0, total_tokens: tokens)
    end
end

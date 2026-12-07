require "test_helper"
require Rails.root.join("test/support/capture_test_helper").to_s

# A capture parsed by the LLM parser while the family is over its daily AI
# quota (Ai::Quota).
class Capture::QuotaExceededErrorTest < ActiveSupport::TestCase
  include CaptureTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @family.update!(timezone: "Asia/Ashgabat") # UTC+5
    use_ai_routes(parse_capture: %w[openai/gpt-4.1-mini])
    Setting.ai_daily_free_tokens = 1_000
    stub_provider("operations" => [ expense_operation.except("date") ])
  end

  teardown do
    Setting.ai_daily_free_tokens = nil
  end

  test "a create over the quota fails with quota_exceeded instead of an empty draft" do
    travel_to Time.utc(2026, 12, 7, 10, 0) do
      spend_quota
      Capture::LlmProviderChain.any_instance.expects(:parse_capture).never
      DebugLogEntry.expects(:capture).never

      capture, created = Capture.start!(user: @user, text: "coffee 25 manat", locale: "ru")

      assert created
      assert capture.failed?
      assert_equal "quota_exceeded", capture.parse_error_code
      assert_equal Time.utc(2026, 12, 7, 19, 0), capture.parse_error_resets_at
      assert_equal I18n.t("captures.errors.quota_exceeded", locale: :ru), capture.parse_error
      assert_equal I18n.t("captures.speech.quota_exceeded", locale: :ru), capture.speech
      assert_empty capture.operations
    end
  end

  test "a retry after the reset parses the capture again" do
    travel_to Time.utc(2026, 12, 7, 10, 0)
    spend_quota
    capture, = Capture.start!(user: @user, text: "coffee", client_ref: "quota-retry", mode: "draft")
    assert_equal "quota_exceeded", capture.parse_error_code

    travel_to capture.parse_error_resets_at
    retried, created = Capture.start!(user: @user, text: "coffee", client_ref: "quota-retry")

    assert_not created
    assert_equal capture.id, retried.id
    assert retried.draft?
    assert_equal 1, retried.operations.size
    assert_nil retried.parse_error_code
    assert_nil retried.parse_error_resets_at
  end

  test "an answer over the quota fails the capture and keeps the answers for the retry" do
    capture = @user.captures.create!(family: @family, input_text: "gave Arslan 50", status: "needs_input", mode: "draft",
                                     operations: [ expense_operation.merge("index" => 0) ],
                                     questions: [ { "id" => "q1", "text" => "Lent or paid?", "options" => [] } ])
    spend_quota

    capture.answer!([ { "question_id" => "q1", "text" => "Lent to him" } ])

    capture.reload
    assert capture.failed?
    assert_equal "quota_exceeded", capture.parse_error_code
    assert_equal [ { "question_id" => "q1", "text" => "Lent to him" } ], capture.answers
    assert_empty capture.questions, "a failed capture has nothing to answer"
    assert_empty capture.operations

    travel_to capture.parse_error_resets_at
    capture.answer!([])

    assert capture.reload.draft?
    assert_equal [ { "question_id" => "q1", "text" => "Lent to him" } ], capture.answers
  end

  test "a family with a super admin is parsed as usual" do
    spend_quota
    @user.update!(role: :super_admin)

    capture, = Capture.start!(user: @user, text: "coffee", mode: "draft")

    assert capture.draft?
    assert_equal 1, capture.operations.size
  end

  private
    def spend_quota
      LlmUsage.create!(family: @family, provider: "openai", model: "gpt-4.1-mini", operation: "parse_capture",
                       prompt_tokens: 1_000, completion_tokens: 0, total_tokens: 1_000)
    end

    def stub_provider(data)
      Provider::Openai.any_instance.stubs(:parse_capture).returns(Provider::Response.new(success?: true, data: data, error: nil))
    end
end

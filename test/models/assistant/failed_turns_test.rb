require "test_helper"

class Assistant::FailedTurnsTest < ActiveSupport::TestCase
  include ProviderTestHelper

  setup do
    @chat = chats(:one)
    @chat.messages.destroy_all
    @user_message = @chat.messages.create!(type: "UserMessage", content: "15 USD landed on Apple Balance", ai_model: "gpt-4.1")
    # Creating a user message queues its own pending reply; start from the user message alone.
    @chat.messages.where.not(id: @user_message.id).destroy_all
    @chat.update!(latest_assistant_response_id: "resp_0")
    @assistant = Assistant.for_chat(@chat)
    @provider = mock
  end

  test "a turn that writes and then fails keeps its tool calls, is marked failed and is logged" do
    pending = pending_reply
    @assistant.expects(:get_model_provider).returns(@provider)
    Assistant::Function::CreateTransaction.any_instance.stubs(:call).returns({ success: true, transaction_id: "txn_1" })
    @provider.stubs(:chat_response).returns(
      provider_success_response(tool_response("resp_1", "create_transaction", { amount: 15 })),
      provider_error_response(StandardError.new("upstream went away"))
    )

    assert_difference -> { DebugLogEntry.where(source: "assistant.builtin").count }, 1 do
      @assistant.respond_to(@user_message, assistant_message: pending)
    end

    pending.reload
    assert_equal "failed", pending.status
    assert_equal [ "create_transaction" ], pending.tool_calls.map(&:function_name)
    assert_includes @chat.reload.technical_error_message, "upstream went away"

    entry = DebugLogEntry.where(source: "assistant.builtin").last
    assert_equal "error", entry.level
    assert_equal @chat.user.family, entry.family
    assert_equal @chat.id, entry.metadata["chat_id"]
    assert_equal @user_message.id, entry.metadata["message_id"]
    assert_equal pending.id, entry.metadata["assistant_message_id"]
    assert_equal "StandardError", entry.metadata["error_class"]
    assert_equal 1, entry.metadata["tool_rounds"]
    assert_equal [ "create_transaction" ], entry.metadata["tool_calls"]
    assert entry.metadata["kept_as_failed"]
  end

  test "a failed turn with no reply text or tool calls is still removed" do
    pending = pending_reply
    @assistant.expects(:get_model_provider).returns(@provider)
    @provider.stubs(:chat_response).returns(provider_error_response(StandardError.new("boom")))

    assert_difference -> { DebugLogEntry.where(source: "assistant.builtin").count }, 1 do
      @assistant.respond_to(@user_message, assistant_message: pending)
    end

    assert_not AssistantMessage.exists?(pending.id)
    assert_equal false, DebugLogEntry.where(source: "assistant.builtin").last.metadata["kept_as_failed"]
  end

  test "a failed turn without a pending bubble is saved when it ran tools" do
    @assistant.expects(:get_model_provider).returns(@provider)
    Assistant::Function::CreateTransaction.any_instance.stubs(:call).returns({ success: true })
    @provider.stubs(:chat_response).returns(
      provider_success_response(tool_response("resp_1", "create_transaction", {})),
      provider_error_response(StandardError.new("boom"))
    )

    assert_difference "AssistantMessage.count", 1 do
      @assistant.respond_to(@user_message)
    end

    failed = @chat.messages.where(type: "AssistantMessage").last
    assert_equal "failed", failed.status
    assert_equal 1, failed.tool_calls.count
  end

  test "a failed turn puts the response chain back where it started" do
    pending = pending_reply
    @assistant.expects(:get_model_provider).returns(@provider)
    Assistant::Function::CreateTransaction.any_instance.stubs(:call).returns({ success: true })
    requests = 0
    @provider.stubs(:chat_response).with do |_prompt, **options|
      requests += 1
      # The second request streams some text and then fails.
      options[:streamer].call(text_chunk("Saved the expense, now ")) if requests == 2
      true
    end.returns(
      provider_success_response(tool_response("resp_1", "create_transaction", {})),
      provider_error_response(StandardError.new("boom"))
    )

    @assistant.respond_to(@user_message, assistant_message: pending)

    assert_equal "resp_0", @chat.reload.latest_assistant_response_id
    assert_equal "failed", pending.reload.status
    assert_equal "Saved the expense, now ", pending.content
  end

  test "retry answers the user message again and tells the model what the failed turn did" do
    failed = failed_reply(
      calls: [
        [ "get_accounts", {}, { accounts: [] } ],
        [ "record_capture", { text: "coffee 25" }, { success: true, capture_id: captures(:draft).id, status: "draft" } ],
        [ "create_transaction", { amount: 15, name: "Apple Balance" }, { success: true, transaction_id: "txn_1" } ]
      ]
    )
    assert @chat.needs_assistant_response?

    @chat.expects(:ask_assistant_later).with(@user_message).once
    @chat.retry_last_message!

    note = Assistant::FailedTurns.note(@chat)
    assert_includes note, "Do not repeat these calls"
    assert_includes note, "create_transaction"
    assert_includes note, "txn_1"
    assert_includes note, "record_capture"
    assert_not_includes note, "get_accounts"
    assert_includes note, "capture #{captures(:draft).id} (draft)"

    pending = pending_reply
    @assistant.expects(:get_model_provider).returns(@provider)
    instructions_seen = nil
    @provider.expects(:chat_response).with do |_prompt, **options|
      instructions_seen = options[:instructions]
      # The failed turn stays out of the replayed history.
      assert options[:messages].none? { |m| m[:tool_calls].present? }
      options[:streamer].call(text_chunk("That was already saved."))
      true
    end.returns(provider_success_response(text_response("resp_2", "That was already saved.")))

    @assistant.respond_to(@user_message, assistant_message: pending)

    assert_includes instructions_seen, note
    assert_equal "complete", pending.reload.status
    assert_equal "failed", failed.reload.status
    assert_nil Assistant::FailedTurns.note(@chat), "a finished reply was told; later ones aren't"
  end

  test "a failed turn that only read data adds no note" do
    failed_reply(calls: [ [ "get_accounts", {}, { accounts: [] } ] ])

    assert_nil Assistant::FailedTurns.note(@chat)
  end

  test "drafts that were confirmed or discarded since are not listed" do
    capture = captures(:draft)
    failed_reply(calls: [ [ "record_capture", { text: "coffee 25" }, { success: true, capture_id: capture.id } ] ])
    capture.update_columns(status: "discarded")

    note = Assistant::FailedTurns.note(@chat)
    assert_includes note, "record_capture"
    assert_not_includes note, "capture #{capture.id}"
  end

  test "the chat shows a failed turn and the changes it made" do
    failed = failed_reply(calls: [ [ "create_transaction", { amount: 15 }, { success: true } ] ])

    html = ApplicationController.render(partial: "assistant_messages/assistant_message", locals: { assistant_message: failed })

    assert_includes html, I18n.t("assistant_messages.failed_turn.title")
    assert_includes html, ERB::Util.html_escape(I18n.t("assistant_messages.failed_turn.changes_kept"))
    assert_includes html, "create_transaction"
    assert_includes html, "&quot;amount&quot;:15"
  end

  private
    def pending_reply
      @chat.messages.create!(type: "AssistantMessage", content: "", ai_model: "gpt-4.1", status: :pending)
    end

    def failed_reply(calls:)
      message = AssistantMessage.new(chat: @chat, content: "", ai_model: "gpt-4.1", status: "failed")
      calls.each_with_index do |(name, args, result), index|
        message.tool_calls << ToolCall::Function.new(
          provider_id: "call_#{index}", provider_call_id: "call_#{index}",
          function_name: name, function_arguments: args, function_result: result
        )
      end
      message.save!(validate: false)
      message
    end

    def tool_response(id, function_name, args)
      Provider::LlmConcept::ChatResponse.new(
        id: id, model: "gpt-4.1", messages: [],
        function_requests: [
          Provider::LlmConcept::ChatFunctionRequest.new(id: "#{id}_call", call_id: "#{id}_call", function_name: function_name, function_args: args.to_json)
        ]
      )
    end

    def text_response(id, text)
      Provider::LlmConcept::ChatResponse.new(
        id: id, model: "gpt-4.1",
        messages: [ Provider::LlmConcept::ChatMessage.new(id: id, output_text: text) ],
        function_requests: []
      )
    end

    def text_chunk(text)
      Provider::LlmConcept::ChatStreamChunk.new(type: "output_text", data: text, usage: nil)
    end
end

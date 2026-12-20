module Provider::LlmConcept
  extend ActiveSupport::Concern

  # Parses a capture sentence into a raw { "operations" => [...], "questions" => [...] }
  # hash; Capture::LlmParser validates it against the family's data.
  def parse_capture(text:, context: {}, conversation: [], model: "", family: nil)
    raise NotImplementedError, "Subclasses must implement #parse_capture"
  end

  ChatMessage = Data.define(:id, :output_text)
  ChatStreamChunk = Data.define(:type, :data, :usage)
  ChatResponse = Data.define(:id, :model, :messages, :function_requests)
  ChatFunctionRequest = Data.define(:id, :call_id, :function_name, :function_args, :extra_content) do
    def initialize(id:, call_id:, function_name:, function_args:, extra_content: nil)
      super
    end
  end

  def chat_response(
    prompt,
    model:,
    instructions: nil,
    functions: [],
    function_results: [],
    tool_choice: nil,
    messages: nil,
    conversation_history: [],
    streamer: nil,
    previous_response_id: nil,
    session_id: nil,
    user_identifier: nil
  )
    raise NotImplementedError, "Subclasses must implement #chat_response"
  end
end

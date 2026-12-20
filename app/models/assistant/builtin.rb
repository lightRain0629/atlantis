class Assistant::Builtin < Assistant::Base
  include Assistant::Provided
  include Assistant::Configurable

  attr_reader :instructions

  class << self
    def for_chat(chat)
      config = config_for(chat)
      new(chat, instructions: config[:instructions], functions: config[:functions])
    end
  end

  def initialize(chat, instructions: nil, functions: [])
    super(chat)
    @instructions = instructions
    @functions = functions
  end

  def respond_to(message, assistant_message: nil)
    assistant_message ||= AssistantMessage.new(chat: chat, content: "", ai_model: message.ai_model)
    starting_response_id = chat.latest_assistant_response_id
    tool_rounds = 0

    # The family's own key answers with its own model while it serves chat.
    llm_provider = FamilyAiKey.provider_for(chat.user.family, :chat) || get_model_provider(message.ai_model)
    assistant_message.ai_model = llm_provider.default_model if llm_provider.is_a?(FamilyAiKey::LlmProvider)
    unless llm_provider
      raise StandardError, build_no_provider_error_message(message.ai_model)
    end

    responder = Assistant::Responder.new(
      message: message,
      instructions: [ instructions, Assistant::FailedTurns.note(chat) ].compact_blank.join("\n\n"),
      function_tool_caller: function_tool_caller,
      llm: llm_provider,
      reply: assistant_message.gate_id
    )

    latest_response_id = starting_response_id

    responder.on(:request) do |waited|
      next unless assistant_message.pending?

      assistant_message.waited!(waited)
      chat.broadcast_pending_status(assistant_message, I18n.t("chats.thinking"))
    end

    responder.on(:output_text) do |text|
      if assistant_message.content.blank?
        Chat.transaction do
          assistant_message.append_text!(text)
          chat.update_latest_response!(latest_response_id)
        end
      else
        assistant_message.append_text!(text)
      end
    end

    responder.on(:response) do |data|
      if data[:function_tool_calls].present?
        tool_rounds += 1
        assistant_message.tool_calls.concat(data[:function_tool_calls])
        latest_response_id = data[:id]
      else
        chat.update_latest_response!(data[:id])
      end
    end

    responder.respond(previous_response_id: latest_response_id)
  rescue => e
    settle_failed_turn(assistant_message)
    # A turn that streamed text moved the chain onto one of its own responses,
    # which may still hold unanswered tool calls; the next turn starts from
    # where this one did.
    chat.update_latest_response!(starting_response_id) if chat.latest_assistant_response_id != starting_response_id
    capture_failed_turn(e, message, assistant_message, tool_rounds)
    chat.add_error(e)
  end

  private

    attr_reader :functions

    # A failed turn that ran tools is kept as `failed` with its tool calls,
    # because what they wrote stays: the chat shows them and the next reply is
    # told about them (Assistant::FailedTurns). The responder's history
    # builders skip failed messages. A blank turn that ran nothing is dropped.
    def settle_failed_turn(assistant_message)
      return if assistant_message.nil? || assistant_message.destroyed?

      ran_tools = assistant_message.tool_calls.any?

      if assistant_message.persisted?
        if assistant_message.content.blank? && !ran_tools
          assistant_message.destroy
        else
          assistant_message.update_columns(status: "failed")
          broadcast_failed_turn(assistant_message)
        end
      elsif ran_tools
        # Unsaved until its first text; a failed message may have none.
        assistant_message.status = "failed"
        assistant_message.save!(validate: false)
      end
    end

    # The error and its Retry button still have to reach the chat.
    def broadcast_failed_turn(assistant_message)
      assistant_message.broadcast_replace_to(chat)
    rescue => e
      Rails.logger.warn("Failed assistant reply #{assistant_message.id} wasn't broadcast: #{e.class}: #{e.message}")
    end

    def capture_failed_turn(error, message, assistant_message, tool_rounds)
      DebugLogEntry.capture(
        category: "assistant",
        level: "error",
        message: "Assistant reply failed: #{error.class}",
        source: "assistant.builtin",
        metadata: {
          chat_id: chat.id,
          message_id: message&.id,
          assistant_message_id: assistant_message&.id,
          ai_model: assistant_message&.ai_model || message&.ai_model,
          error_class: error.class.name,
          error_message: error.message.to_s.truncate(1_000),
          tool_rounds: tool_rounds.to_i,
          tool_calls: assistant_message ? assistant_message.tool_calls.map(&:function_name) : [],
          kept_as_failed: assistant_message&.persisted? || false
        },
        family: chat.user&.family
      )
    end

    def function_tool_caller
      @function_tool_caller ||= Assistant::FunctionToolCaller.new(
        functions.map { |fn| fn.new(chat.user) }
      )
    end

    def build_no_provider_error_message(requested_model)
      available_providers = registry.providers
      if available_providers.empty?
        "No LLM provider configured that supports model '#{requested_model}'. " \
          "Please configure an LLM provider (e.g., OpenAI) in settings."
      else
        provider_details = available_providers.map do |provider|
          "  - #{provider.provider_name}: #{provider.supported_models_description}"
        end.join("\n")
        "No LLM provider configured that supports model '#{requested_model}'.\n\n" \
          "Available providers:\n#{provider_details}\n\n" \
          "Please either:\n" \
          "  1. Use a supported model from the list above, or\n" \
          "  2. Configure a provider that supports '#{requested_model}' in settings."
      end
    end
end

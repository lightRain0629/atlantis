# Replies that stopped with an error after they had run tools. What those tools
# wrote stays, so a failed reply keeps its tool calls, the chat shows them, and
# the next reply is told about them in its instructions. Without that a Retry
# runs the same money changes a second time.
#
# The note goes into the instructions rather than the replayed history: every
# provider path sends instructions on each request, while the Responses API
# chains history through previous_response_id and never sees failed turns.
module Assistant::FailedTurns
  READ_ONLY_PREFIXES = %w[get_ list_ search_ preview_].freeze
  OPEN_CAPTURE_STATUSES = %w[draft needs_input].freeze
  MAX_LISTED_CALLS = 20
  MAX_VALUE_LENGTH = 300

  class << self
    # Failed replies with tool calls since the chat's last finished reply. A
    # finished reply was given this note, so older failures are already known.
    def since_last_reply(chat)
      replies = chat.messages.where(type: "AssistantMessage")
      last_reply_at = replies.where(status: "complete").maximum(:created_at)

      failed = replies.where(status: "failed").includes(:tool_calls).ordered
      failed = failed.where("messages.created_at > ?", last_reply_at) if last_reply_at
      failed.select { |message| message.tool_calls.any? }
    end

    # The calls that may have changed data, oldest first.
    def write_calls(message)
      message.tool_calls.select { |tool_call| write_call?(tool_call) }.sort_by(&:created_at)
    end

    def write_call?(tool_call)
      READ_ONLY_PREFIXES.none? { |prefix| tool_call.function_name.to_s.start_with?(prefix) }
    end

    # One line of JSON, cut to a length a prompt or a chat bubble can carry.
    def summary(value)
      text = value.is_a?(String) ? value : value.to_json
      text.to_s.squish.truncate(MAX_VALUE_LENGTH)
    end

    # Instructions for the next reply in the chat, or nil when no failed reply
    # changed anything.
    def note(chat)
      calls = since_last_reply(chat).flat_map { |message| write_calls(message) }
      return if calls.empty?

      lines = [
        "An earlier reply in this chat stopped with an error after it had already run tools. " \
          "Whatever those tools saved, changed or deleted is still in place; nothing was rolled back. " \
          "Do not repeat these calls. Check the current state with read tools before changing anything " \
          "related, and tell the user what had already been done.",
        "Calls the failed reply made, oldest first:"
      ]
      calls.first(MAX_LISTED_CALLS).each do |call|
        lines << "- #{call.function_name}(#{summary(call.function_arguments)}) -> #{summary(call.function_result)}"
      end
      lines << "- (#{calls.size - MAX_LISTED_CALLS} more not shown)" if calls.size > MAX_LISTED_CALLS

      drafts = open_drafts(chat, calls)
      if drafts.any?
        lines << "Drafts it left open. Ask the user whether to save each one (confirm_capture) or throw it away (undo_capture):"
        drafts.each { |capture| lines << "- capture #{capture.id} (#{capture.status}): #{capture.input_text.to_s.truncate(120).inspect}" }
      end

      lines.join("\n")
    end

    private
      def open_drafts(chat, calls)
        ids = calls.filter_map do |call|
          result = call.function_result
          result.is_a?(Hash) && (result["capture_id"] || result[:capture_id])
        end.uniq
        user = chat.user
        return [] if ids.empty? || user.nil?

        user.captures.where(family_id: user.family_id, id: ids, status: OPEN_CAPTURE_STATUSES).order(:created_at).to_a
      end
  end
end

# Shared by the capture tools (record_capture, answer_capture, confirm_capture,
# undo_capture, get_captures): finds the user's own captures and describes one
# the same way every time, with the step the model should take next.
module Assistant::Function::CaptureSupport
  private
    def find_capture(id)
      return unless valid_uuid?(id)

      user.captures.where(family_id: family.id).find_by(id: id)
    end

    def capture_not_found
      error("capture_not_found", "No capture with that id. get_captures lists recent ones.")
    end

    def capture_result(capture)
      {
        success: true,
        capture_id: capture.id,
        status: capture.status,
        text: capture.input_text,
        operations: capture.operations.each_with_index.map { |op, index| operation_row(op, index) },
        questions: capture.questions.map { |q| q.slice("id", "text", "options") },
        error: capture.failed? ? capture.parse_error : nil,
        next_step: next_step(capture)
      }.compact
    end

    def operation_row(op, index)
      {
        index: index,
        summary: op["summary"],
        kind: op["kind"],
        amount: op["amount"],
        currency: op["currency"],
        date: op["date"],
        name: op["name"],
        counterparty: op.dig("counterparty", "name"),
        confidence: op["confidence"],
        explanation: op["explanation"]
      }.compact
    end

    def next_step(capture)
      case capture.status
      when "needs_input"
        "Ask the user these questions in their own words, then pass their answers to answer_capture."
      when "draft"
        if capture.operations.empty?
          "Nothing could be read as a record. Ask the user what the money was for and how much, then call record_capture again."
        else
          "Show the user each summary and ask whether to save. On yes, call confirm_capture; to change something, " \
            "call confirm_capture with the corrected operations, or undo_capture to throw the draft away."
        end
      when "auto_saved", "confirmed"
        "Saved. Tell the user briefly what was recorded. undo_capture reverses it within #{Capture::UNDO_WINDOW.inspect}."
      when "discarded"
        capture.undone? ? "Undone; the records it created were deleted." : "Nothing is saved from this capture."
      when "failed"
        "Parsing failed. Tell the user the error, or retry with record_capture and explicit operations."
      end
    end

    def capture_error(e)
      details = e.respond_to?(:details) ? e.details : nil
      { success: false, error: e.code, message: e.message, details: details }.compact
    end

    def error(key, message)
      { success: false, error: key, message: message }
    end
end

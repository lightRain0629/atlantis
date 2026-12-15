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
        records: capture.saved? ? record_rows(capture) : nil,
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
        to_amount: op["to_amount"],
        to_amount_estimated: (true if op["to_amount_estimated"] == true),
        fee: op["fee"],
        date: op["date"],
        name: op["name"],
        counterparty: op.dig("counterparty", "name"),
        confidence: op["confidence"],
        explanation: op["explanation"]
      }.compact
    end

    # Every entry a saved capture created, fee legs included, so the model
    # doesn't add one of them again.
    def record_rows(capture)
      entries = capture.entries.preload(:account, :entryable).index_by(&:id)
      capture.entry_ids.filter_map { |id| entries[id] }.map do |entry|
        transaction = entry.entryable if entry.entryable_type == "Transaction"
        {
          entry_id: entry.id,
          kind: record_kind(entry, transaction),
          name: entry.name,
          amount: entry.amount.abs.to_s("F"),
          direction: entry.amount.negative? ? "in" : "out",
          currency: entry.currency,
          account: entry.account.name,
          category: transaction&.category&.name,
          date: entry.date.iso8601
        }.compact
      end
    end

    # A transfer's fee legs point at the transfer; an expense's fee leg has
    # the "-fee" idempotency key Capture::Recorder gives it.
    def record_kind(entry, transaction)
      return entry.entryable_type.underscore unless transaction
      return "fee" if transaction.transfer_id.present? || entry.idempotency_key.to_s.end_with?("-fee")

      transaction.transfer? ? "transfer" : "transaction"
    end

    def next_step(capture)
      step = case capture.status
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
        "Saved. records lists everything this created, fees included: don't record any of it again. " \
          "Tell the user briefly what was recorded. undo_capture reverses it within #{Capture::UNDO_WINDOW.inspect}."
      when "discarded"
        capture.undone? ? "Undone; the records it created were deleted." : "Nothing is saved from this capture."
      when "failed"
        "Parsing failed. Tell the user the error, or retry with record_capture and explicit operations."
      end

      [ step, estimate_step(capture) ].compact.join(" ")
    end

    # An exchange whose received amount came from the rate table, not from
    # the user: they have to hear it is an estimate and give the real amount.
    def estimate_step(capture)
      return unless capture.draft? || capture.saved?

      indexes = capture.operations.each_index.select do |i|
        op = capture.operations[i]
        op.is_a?(Hash) && op["to_amount_estimated"] == true
      end
      return if indexes.empty?

      fix = if capture.draft?
        "pass it as to_amount to confirm_capture before saving"
      else
        "if it differs, offer to undo this capture and record it again with that amount"
      end
      "Operation #{indexes.join(', ')}: to_amount is an estimate from the exchange rate table, not what arrived. " \
        "Tell the user it is an estimate, with the rate from the explanation, ask how much actually arrived, and #{fix}."
    end

    def capture_error(e)
      details = e.respond_to?(:details) ? e.details : nil
      { success: false, error: e.code, message: e.message, details: details }.compact
    end

    def error(key, message)
      { success: false, error: key, message: message }
    end
end

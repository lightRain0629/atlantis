# Records money the user describes in words, as the phone's quick capture
# does: expenses, income, transfers and exchanges between their accounts, and
# debts with people (borrowed, lent, paid back). The text goes through the
# capture parser and the same checks as every other capture; small, familiar
# expenses may be saved straight away under the user's auto-save policy, and
# everything else waits for confirm_capture. The contract is
# docs/personal/capture-api.md.
class Assistant::Function::RecordCapture < Assistant::Function
  include Assistant::Function::CaptureSupport

  class << self
    def name
      "record_capture"
    end

    def description
      <<~INSTRUCTIONS
        Records money the user tells you about, in their own words, in any language: spending,
        income, moving money between their own accounts (also across currencies), and debts with
        people: borrowed from, lent to, paid back, got paid back.

        Prefer this over create_transaction whenever the user describes something that happened
        ("coffee 25 manat", "lent Batyr 100 usd", "Ayshirin paid back her debt with 325 TMT",
        "moved 1000 from savings to cash"). Pass their words unchanged in `text`; one call can
        record several things. The parser knows their accounts, categories, people and what each
        person still owes.

        The result lists each parsed operation with a one-line `summary`, any `questions`, and a
        `next_step` to follow:
        - status "needs_input": ask the questions, then call answer_capture.
        - status "draft": show the summaries and ask the user to confirm, then call confirm_capture.
        - status "auto_saved": already saved under the user's auto-save rules; say what was saved.

        A saved capture's `records` list every record it created, fee legs included ("with 0.15
        usd fee" already records the fee): never create any of them again. An operation with
        `to_amount_estimated` got its received amount from the rate table: tell the user it is an
        estimate and ask how much actually arrived.

        If you have already worked out the exact records yourself, you may also pass `operations`
        (the capture operation shape: kind, amount, currency, account_id, and to_account_id,
        to_amount, rate, category_id, counterparty {name}, date, name, notes, confidence as needed).
        They are checked like any other capture, and the server parser is skipped.
      INSTRUCTIONS
    end
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(
      required: %w[text],
      properties: {
        text: {
          type: "string",
          description: "What the user said about the money, in their words (\"40 тмт обед\", \"lent Batyr 100 usd\")."
        },
        mode: {
          type: "string",
          enum: Capture::MODES,
          description: "auto (default): save straight away when the user's auto-save rules allow (small, familiar expenses), otherwise wait for confirm_capture. draft: never save without confirm_capture."
        },
        operations: {
          type: "array",
          items: { type: "object" },
          description: "Optional. Records you already worked out, in the capture operation shape. Skips the server parser."
        }
      }
    )
  end

  def call(params = {})
    text = params["text"].to_s.strip
    return error("invalid_text", "text is required: what the user said about the money.") if text.empty?

    mode = params["mode"].presence || "auto"
    return error("invalid_mode", "mode must be auto or draft.") unless Capture::MODES.include?(mode)

    operations = params["operations"]
    return error("invalid_operations", "operations must be an array of objects.") unless operations.nil? || operations.is_a?(Array)

    capture, _created = Capture.start!(
      user: user, text: text, source: "assistant", mode: mode, locale: user.locale.presence,
      operations: operations.presence, parser: operations.present? ? "assistant" : nil
    )
    capture_result(capture)
  rescue Capture::Error => e
    capture_error(e)
  end
end

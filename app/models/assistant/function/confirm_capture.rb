# Saves a draft capture's records once the user agreed, optionally with the
# operations they corrected.
class Assistant::Function::ConfirmCapture < Assistant::Function
  include Assistant::Function::CaptureSupport

  class << self
    def name
      "confirm_capture"
    end

    def description
      <<~INSTRUCTIONS
        Saves a draft capture's records. Call it only after the user agreed to the summaries
        record_capture showed. To save something different, pass the full corrected `operations`
        list (each operation as record_capture returned it, with your changes; ids from
        get_accounts and get_categories). A capture that still has questions needs answer_capture
        first. Confirming twice saves once. The result's `records` list everything saved, fee
        legs included; don't create any of them again.
      INSTRUCTIONS
    end
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(
      required: %w[capture_id],
      properties: {
        capture_id: { type: "string", description: "The capture_id from record_capture." },
        operations: {
          type: "array",
          items: { type: "object" },
          description: "Optional. The whole corrected operations list, replacing the parsed one."
        }
      }
    )
  end

  def call(params = {})
    capture = find_capture(params["capture_id"])
    return capture_not_found unless capture

    operations = params["operations"]
    return error("invalid_operations", "operations must be an array of objects.") unless operations.nil? || operations.is_a?(Array)

    capture_result(capture.confirm!(operations.presence && full_operations(capture, operations)))
  rescue Capture::Error => e
    capture_error(e)
  end

  private
    # The model sees a shortened row per operation; a correction it sends back
    # keeps the parsed fields it didn't mention (accounts, ids, rate). A new
    # received amount or rate replaces an estimate and the explanation of it.
    def full_operations(capture, operations)
      operations.each_with_index.map do |op, index|
        next op unless op.is_a?(Hash)

        parsed = capture.operations[op["index"] || index] || {}
        if parsed["to_amount_estimated"] && (op.key?("to_amount") || op.key?("rate"))
          parsed = parsed.except("to_amount_estimated", "explanation")
        end
        parsed.except("summary", "recurring_match", "index").merge(op.except("index", "summary"))
      end
    end
end

# Takes a capture back: deletes the records a saved one created (within
# Capture::UNDO_WINDOW), or throws a draft away.
class Assistant::Function::UndoCapture < Assistant::Function
  include Assistant::Function::CaptureSupport

  class << self
    def name
      "undo_capture"
    end

    def description
      <<~INSTRUCTIONS
        Undoes a capture: deletes the records a saved capture created (within 7 days of the
        capture), or throws away a draft that wasn't saved. Use it when the user says a record
        was wrong or not wanted ("undo that", "cancel the last one"); get_captures finds recent
        captures when you don't have the id.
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
        capture_id: { type: "string", description: "The capture to undo." }
      }
    )
  end

  def call(params = {})
    capture = find_capture(params["capture_id"])
    return capture_not_found unless capture
    return capture_result(capture).merge(next_step: "Already undone; its records were deleted. Nothing more to do.") if capture.undone?

    capture.saved? ? capture.undo! : capture.discard!
    capture_result(capture.reload)
  rescue Capture::Error => e
    capture_error(e)
  end
end

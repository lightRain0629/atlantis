# Answers the questions a capture asked ("Was the 100 USDT to Arslan a
# payment, a loan, or a transfer?") and parses it again with the answers.
class Assistant::Function::AnswerCapture < Assistant::Function
  include Assistant::Function::CaptureSupport

  class << self
    def name
      "answer_capture"
    end

    def description
      <<~INSTRUCTIONS
        Answers the questions record_capture asked and reads the capture again with the answers.
        Pass the user's answer to each question by its id, in their words. The result has the same
        shape as record_capture's; follow its next_step.
      INSTRUCTIONS
    end
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(
      required: %w[capture_id answers],
      properties: {
        capture_id: { type: "string", description: "The capture_id from record_capture." },
        answers: {
          type: "array",
          description: "One answer per question.",
          items: {
            type: "object",
            properties: {
              question_id: { type: "string", description: "The question's id, such as q1." },
              text: { type: "string", description: "The user's answer, in their words." }
            },
            required: %w[question_id text]
          }
        }
      }
    )
  end

  def call(params = {})
    capture = find_capture(params["capture_id"])
    return capture_not_found unless capture

    answers = params["answers"]
    return error("invalid_answers", "answers must be a list of { question_id, text }.") unless answers.is_a?(Array) && answers.any?

    capture_result(capture.answer!(answers))
  rescue Capture::Error => e
    capture_error(e)
  end
end

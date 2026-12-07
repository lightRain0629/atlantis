# The capture parser that asks the family's LLM (feature :parse_capture) to
# turn a sentence into operations, then validates every field against the
# family's own data before Capture sees it: ids must belong to the family,
# amounts and dates must parse, and fields a kind can't use are dropped.
# Without AI available it behaves like the stub parser (an empty draft).
class Capture::LlmParser
  MAX_QUESTIONS = 3
  CONFIDENT = 0.8

  def call(capture)
    @capture = capture
    @llm_provider = nil
    return Capture::Parser.new.call(capture) unless llm_provider.available?

    raw = llm_provider.parse_capture(
      text: capture.input_text.to_s,
      context: context,
      conversation: conversation,
      family: family
    )
    raise Capture::Error, "LLM provider failed: #{raw.error&.message}" unless raw.success?

    data = raw.data.is_a?(Hash) ? raw.data.stringify_keys : {}
    operations = Array(data["operations"]).filter_map { |op| sanitize_operation(op) }
    questions = Array(data["questions"]).first(MAX_QUESTIONS).filter_map { |q| sanitize_question(q) }
    # Questions only matter while something is still unclear; small models
    # tend to ask anyway once every operation is already settled.
    questions = [] if operations.any? && operations.all? { |op| op["confidence"].to_f >= CONFIDENT }

    { operations: operations, questions: questions, speech: nil, parser: "server:llm" }
  end

  private
    attr_reader :capture

    def family = capture.family

    # The family's own key, or the platform's routes in order (Capture::LlmProviderChain).
    def llm_provider
      @llm_provider ||= Capture::LlmProviderChain.new(family: family, user: capture.user)
    end

    def parse_context
      @parse_context ||= Capture::ParseContext.new(family: family, user: capture.user)
    end

    def context = parse_context.to_h

    # Each earlier question with the answer the person gave.
    def conversation
      by_id = capture.questions.index_by { |q| q["id"] }
      capture.answers.filter_map do |answer|
        question = by_id[answer["question_id"]]
        { question: question ? question["text"] : answer["question_id"], answer: answer["text"] }
      end
    end

    def sanitizer
      Capture::OperationSanitizer.new(parse_context, input_text: capture.input_text)
    end

    def sanitize_operation(raw) = sanitizer.operation(raw)

    def sanitize_question(raw) = sanitizer.question(raw)
end

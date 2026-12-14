# Stands in for the server parser when the phone already parsed the input
# (rules + history, Apple Foundation Models or its own model), or the
# assistant passed operations it worked out itself. Its operations
# go through the same Capture::OperationSanitizer as the LLM's. When none of
# them survive, the input is parsed on the server after all; when only some
# do, the capture stays a draft so the person sees what was left out.
class Capture::DeviceParser
  def initialize(operations, parser:)
    raise ArgumentError, "parser must be one of #{Capture::CLIENT_PARSERS.join(', ')}" unless Capture::CLIENT_PARSERS.include?(parser)

    @operations = Array(operations)
    @parser = parser
  end

  def call(capture)
    context = Capture::ParseContext.new(family: capture.family, user: capture.user)
    sanitizer = Capture::OperationSanitizer.new(context, input_text: capture.input_text, locale: capture.effective_locale)
    sanitized, questions = sanitizer.operations(operations.first(Capture::MAX_OPERATIONS))

    if sanitized.empty? && capture.input_text.present?
      Capture.parser.call(capture)
    else
      { operations: sanitized, questions: questions, speech: nil, parser: parser, auto_save: sanitized.size == operations.size }
    end
  end

  private
    attr_reader :operations, :parser
end

# Turns a capture's input (text, later files) and its answers into operations.
# Contract: #call(capture) returns { operations: [Operation hash], questions:
# [Question hash], speech: String or nil }.
#
# This stub returns an empty draft, so a capture can still be filled in by
# hand with PATCH. The LLM parser (A4b) replaces it through Capture.parser.
class Capture::Parser
  def call(_capture)
    { operations: [], questions: [], speech: nil }
  end
end

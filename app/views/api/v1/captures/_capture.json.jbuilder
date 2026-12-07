# frozen_string_literal: true

json.id capture.id
json.status capture.status
json.source capture.source
json.parser capture.parser
json.input do
  json.text capture.input_text
  json.files capture.files do |file|
    json.id file.id
    json.filename file.filename.to_s
    json.content_type file.content_type
  end
end
json.operations capture.operations
json.questions capture.questions
json.speech capture.speech
if capture.failed?
  json.error do
    json.code capture.parse_error_code.presence || "parse_failed"
    json.message capture.parse_error
    json.resets_at capture.parse_error_resets_at.utc.iso8601 if capture.parse_error_resets_at
  end
else
  json.error nil
end
json.auto_saved capture.auto_saved_at.present?
json.entry_ids capture.entry_ids
json.created_at capture.created_at.utc.iso8601
json.confirmed_at capture.confirmed_at&.utc&.iso8601

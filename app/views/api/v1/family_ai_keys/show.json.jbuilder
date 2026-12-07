# frozen_string_literal: true

json.provider @family_ai_key.provider
json.model @family_ai_key.model
json.api_key_last4 @family_ai_key.api_key_last4
json.features @family_ai_key.features
json.last_verified_at @family_ai_key.last_verified_at&.utc&.iso8601
json.created_at @family_ai_key.created_at.utc.iso8601
json.updated_at @family_ai_key.updated_at.utc.iso8601

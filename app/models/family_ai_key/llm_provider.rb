# Provider::Openai on a family's own key. Every AI call on the key goes through
# it, so these rules hold for every feature:
#
# - The key's model answers, whatever model the caller names (a chat message
#   names the platform's model it was started with).
# - No instance OPENAI_EXTRA_HEADERS: they can carry the platform gateway's
#   credentials.
# - Usage rows written during a call carry metadata["key"] = "family"
#   (FamilyAiKey::LlmProvider.calling, read by LlmUsage), so Ai::Quota leaves
#   them out.
# - A failure of the key itself (KEY_FAILURES) comes back as a
#   FamilyAiKey::FailedError asking to fix or remove the key, and is logged for
#   support. The caller never retries on the platform key.
class FamilyAiKey::LlmProvider < Provider::Openai
  CALLS = %i[chat_response auto_categorize suggest_bill_setup parse_capture auto_detect_merchants
             enhance_provider_merchants process_pdf extract_bank_statement].freeze
  # Failures of the key or the provider behind it, as Ai::Error names them.
  # Anything else (an unusable answer, a too-long input) is an ordinary failure.
  KEY_FAILURES = %i[unauthorized no_credit rate_limited model_missing unreachable timeout upstream].freeze
  # Key failures where the provider didn't answer: worth another try, not a fix.
  TRANSIENT_FAILURES = %i[unreachable timeout upstream].freeze

  # Whether usage rows written now belong to a call on a family key.
  def self.calling?
    Current.family_ai_key_call == true
  end

  def self.calling
    previous = Current.family_ai_key_call
    Current.family_ai_key_call = true
    yield
  ensure
    Current.family_ai_key_call = previous
  end

  def initialize(access_token, uri_base: nil, model: nil, family: nil, request_timeout: nil)
    @family = family
    super(access_token, uri_base: uri_base, model: model, extra_headers: {}, request_timeout: request_timeout)
  end

  # The instance's OPENAI_SUPPORTS_RESPONSES_ENDPOINT describes the platform's
  # endpoint, not the family's provider.
  def supports_responses_endpoint? = !custom_provider?

  CALLS.each do |call|
    define_method(call) do |*args, **kwargs, &block|
      response = self.class.calling { super(*args, **kwargs.merge(model: default_model), &block) }
      response.success? ? response : key_failure(response, call)
    end
  end

  private
    # Every call reports what kind of failure it was (failure_code), as
    # parse_capture does, so key failures can be told from the rest.
    def default_error_transformer(error) = capture_error(error)

    def key_failure(response, call)
      reason = response.error.try(:failure_code)
      return response unless KEY_FAILURES.include?(reason)

      DebugLogEntry.capture(
        category: "family_ai_key",
        level: "error",
        message: "The family's AI key failed (#{reason}) during #{call}; it doesn't fall back to the platform key",
        source: self.class.name,
        family: @family,
        metadata: { operation: call.to_s, failure_code: reason.to_s, model: default_model }
      )
      Provider::Response.new(success?: false, data: nil, error: FamilyAiKey::FailedError.new(reason))
    end
end

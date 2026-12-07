# Which LLM a capture is parsed with, used by Capture::LlmParser as its provider.
#
# - A family with its own key (FamilyAiKey) is parsed only with that key, and
#   its usage rows carry metadata["key"] = "family". A failing key doesn't fall
#   back to the platform key: the parse fails with Capture::FamilyAiKeyFailedError,
#   so the person fixes or removes the key.
# - Otherwise the platform's routes for :parse_capture are tried in order
#   (Ai::Router#resolve → Ai::Plan#routes), moving to the next route when one
#   doesn't answer, times out or fails with a 5xx. The last failure is returned.
#
# Other features would get the family key through a family route in Ai::Config;
# for now only parse_capture uses it.
class Capture::LlmProviderChain
  FEATURE = :parse_capture
  # Failures a later route may not share, as Provider::Openai#parse_capture
  # reports them in failure_code.
  OUTAGES = %i[unreachable timeout upstream].freeze

  def initialize(family:, user:)
    @family, @user = family, user
  end

  def family_key
    return @family_key if defined?(@family_key)

    @family_key = @family&.ai_key
  end

  # Whether the capture can be parsed, and if not why (Ai::Availability). A
  # family key needs only the person's consent; the platform's routes need the
  # router's yes, which is also where the daily Ai::Quota says :quota_exceeded.
  def availability
    @availability ||= if family_key
      reason = Ai::Consent.denial(FEATURE, family: @family, user: @user)
      reason ? Ai::Availability.unavailable(FEATURE, reason) : Ai::Availability.available(FEATURE)
    else
      platform_resolution.is_a?(Ai::Plan) ? Ai::Availability.available(FEATURE) : platform_resolution
    end
  end

  def available? = availability.available?

  # @return [Provider::Response] the first success, or the failure that ended the chain
  def parse_capture(**params)
    return parse_with_family_key(**params) if family_key

    providers = platform_providers
    raise Capture::Error, "No LLM provider configured" if providers.empty?

    response = nil
    providers.each_with_index do |(route, provider), index|
      response = provider.parse_capture(**params)
      return response if response.success? || !outage?(response.error) || index == providers.size - 1

      log_failover(route, response.error)
    end
    response
  end

  private
    def parse_with_family_key(**params)
      response = family_key.llm_provider.parse_capture(**params, usage_metadata: { key: "family" })
      return response if response.success?

      raise Capture::FamilyAiKeyFailedError.new(reason: response.error&.failure_code)
    end

    # [route, provider] for each route that can parse a capture: an
    # OpenAI-compatible endpoint, which Provider::Openai#parse_capture serves.
    # The router's answer for the platform's routes, asked once per parse: an
    # Ai::Plan, or an Ai::Availability with the reason nothing may run.
    def platform_resolution
      @platform_resolution ||= Ai::Router.new(family: @family, user: @user).resolve(FEATURE)
    end

    def platform_providers
      routes = platform_resolution.is_a?(Ai::Plan) ? platform_resolution.routes : []
      routes.filter_map do |route|
        next unless route.endpoint.protocol == :compatible

        [ route, Provider::Openai.new(route.endpoint.api_key, uri_base: route.endpoint.base_url, model: route.model.name) ]
      rescue Provider::Error => error
        Rails.logger.warn("Capture parsing skips #{route.inspect}: #{error.message}")
        nil
      end
    end

    def outage?(error)
      OUTAGES.include?(error.try(:failure_code))
    end

    def log_failover(route, error)
      DebugLogEntry.capture(
        category: "capture",
        level: "warn",
        message: "Capture parsing moves past #{route.endpoint.name}/#{route.model.name}: #{error.failure_code}",
        source: "capture_parser",
        family: @family,
        user: @user,
        metadata: { route: route.model.to_event, failure_code: error.failure_code.to_s }
      )
    end
end

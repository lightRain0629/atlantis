# Which LLM a capture is parsed with, used by Capture::LlmParser as its provider.
#
# - A family whose own key (FamilyAiKey) serves parse_capture is parsed only
#   with that key, and its usage rows carry metadata["key"] = "family". When the
#   key itself fails (refused, no credit, rate limited, provider down) the parse
#   fails with Capture::FamilyAiKeyFailedError, so the person fixes or removes
#   the key; it never moves to the platform key. Any other failure (an unusable
#   answer) is returned like a platform failure.
# - Otherwise the platform's routes for :parse_capture are tried in order
#   (Ai::Router#resolve, then Ai::Plan#routes), each with its endpoint's headers
#   and timeout, moving to the next route when one doesn't answer, times out or
#   fails with a 5xx. The last failure is returned. Only OpenAI-compatible routes
#   can parse, so there is something to move to only once a second compatible
#   endpoint is configured.
class Capture::LlmProviderChain
  FEATURE = :parse_capture
  # Failures a later route may not share, as Provider::Openai#parse_capture
  # reports them in failure_code.
  OUTAGES = %i[unreachable timeout upstream].freeze

  def initialize(family:, user:)
    @family, @user = family, user
  end

  # The family's key, when it serves capture parsing.
  def family_key
    return @family_key if defined?(@family_key)

    key = @family&.ai_key
    @family_key = (key if key&.serves?(FEATURE))
  end

  # Whether the capture can be parsed, and if not why (Ai::Availability), as
  # the router says: a family key needs only consent; the platform's routes also
  # need configuration and the daily Ai::Quota (:quota_exceeded).
  def availability
    @availability ||= resolution.is_a?(Ai::Plan) ? Ai::Availability.available(FEATURE) : resolution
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
      response = family_key.llm_provider.parse_capture(**params)
      return response unless response.error.is_a?(FamilyAiKey::FailedError)

      raise Capture::FamilyAiKeyFailedError.new(reason: response.error.failure_code)
    end

    # The router's answer, asked once per parse: an Ai::Plan, or an
    # Ai::Availability with the reason nothing may run.
    def resolution
      @resolution ||= Ai::Router.new(family: @family, user: @user).resolve(FEATURE)
    end

    # [route, provider] for each route that can parse a capture: an
    # OpenAI-compatible endpoint, which Provider::Openai#parse_capture serves.
    def platform_providers
      routes = resolution.is_a?(Ai::Plan) ? resolution.routes : []
      routes.filter_map do |route|
        endpoint = route.endpoint
        next unless endpoint.protocol == :compatible

        provider = Provider::Openai.new(endpoint.api_key, uri_base: endpoint.base_url, model: route.model.name,
                                        extra_headers: endpoint.extra_headers, request_timeout: endpoint.timeout_seconds)
        [ route, provider ]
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

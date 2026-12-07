# The resolution path: for this feature, family and user, what may run, and if
# nothing may, why. Every feature asks it, through Ai.available? and Ai.availability, instead of
# looking for a provider itself.
#
# It reads only Ai::Config, Ai::Routes, Ai::Consent and the family's daily Ai::Quota, and never
# looks at liveness: down endpoints are the caller's concern at run time, so availability doesn't
# flicker.
class Ai::Router
  def initialize(family:, user: nil, config: Ai::Config.current)
    @family, @user, @config = family, user, config
  end

  # @return [Ai::Plan, Ai::Availability] a plan, or an unavailable availability with its reason
  def resolve(feature)
    feature = feature.to_sym
    spec = Ai::Routes.fetch(feature)
    listed = @config.routes_for(spec[:route_of] || feature)
                    .select { |route| route.agent? == agent_chat?(feature) && route.serves_user?(@user) && route.serves?(@family) }
    return Ai::Availability.unavailable(feature, :not_configured) if listed.empty?   # first: nothing to consent to

    if (reason = Ai::Consent.denial(feature, family: @family, user: @user))
      return Ai::Availability.unavailable(feature, reason)
    end

    capable = listed.select { |route| route.agent? || route.model_capable?(Ai::Routes.needs_for(feature)) }
    return Ai::Availability.unavailable(feature, :capability_missing) if capable.empty?
    return Ai::Availability.unavailable(feature, :quota_exceeded) if over_quota?(feature)

    Ai::Plan.new(feature:, lane: spec[:lane], routes: capable)
  end

  private
    # An agent endpoint serves chat for families whose chat mode is external, and nothing else.
    def agent_chat?(feature) = feature == :chat && @family&.chat_mode_external? || false

    # The platform's daily quota stops a feature unless the family's own key serves it.
    def over_quota?(feature) = !own_key_serves?(feature) && Ai::Quota.for(@family).exceeded?

    # Whether the family's own key (FamilyAiKey) pays for this feature. Only parse_capture uses
    # the key so far, and Capture::LlmProviderChain sends it there without asking the router, so
    # every plan the router makes runs on the platform key. A feature the key comes to serve
    # through a family route in Ai::Config answers true here.
    def own_key_serves?(_feature) = false
end

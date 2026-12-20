# The resolution path: for this feature, family and user, what may run, and if
# nothing may, why. Every feature asks it, through Ai.available? and Ai.availability, instead of
# looking for a provider itself.
#
# It reads only Ai::Config, Ai::Routes, Ai::Consent, the family's own key (FamilyAiKey) and its
# daily Ai::Quota, and never looks at liveness: down endpoints are the caller's concern at run
# time, so availability doesn't flicker. A feature the family's key serves is planned on the key.
class Ai::Router
  def initialize(family:, user: nil, config: Ai::Config.current)
    @family, @user, @config = family, user, config
  end

  # @return [Ai::Plan, Ai::Availability] a plan, or an unavailable availability with its reason
  def resolve(feature)
    feature = feature.to_sym
    spec = Ai::Routes.fetch(feature)
    return family_key_plan(feature, spec) if own_key_serves?(feature)

    listed = @config.routes_for(spec[:route_of] || feature)
                    .select { |route| route.agent? == agent_chat?(feature) && route.serves_user?(@user) }
    return Ai::Availability.unavailable(feature, :not_configured) if listed.empty?   # first: nothing to consent to

    if (reason = Ai::Consent.denial(feature, family: @family, user: @user))
      return Ai::Availability.unavailable(feature, reason)
    end

    capable = listed.select { |route| route.agent? || route.model_capable?(Ai::Routes.needs_for(feature)) }
    return Ai::Availability.unavailable(feature, :capability_missing) if capable.empty?
    if (part = spec[:requires]) && capable.none? { _1.model_capable?(Ai::Routes.needs_for(feature)[part]) }
      return Ai::Availability.unavailable(feature, :capability_missing)
    end
    return Ai::Availability.unavailable(feature, :quota_exceeded) if over_quota?(feature)

    Ai::Plan.new(feature:, lane: spec[:lane], routes: capable)
  end

  private
    # An agent endpoint serves chat for families whose chat mode is external, and nothing else.
    def agent_chat?(feature) = feature == :chat && @family&.chat_mode_external? || false

    # The platform's daily quota stops the features that run on the platform's key.
    def over_quota?(_feature) = Ai::Quota.for(@family).exceeded?

    # Whether the family's own key (FamilyAiKey) pays for this feature.
    def own_key_serves?(feature) = @family&.ai_key&.serves?(feature) || false

    # The family's key as the feature's only route: the platform's configuration and its quota
    # don't apply, the person's or family's consent does. Nothing moves to a platform route when
    # the key fails.
    def family_key_plan(feature, spec)
      if (reason = Ai::Consent.denial(feature, family: @family, user: @user))
        return Ai::Availability.unavailable(feature, reason)
      end

      Ai::Plan.new(feature:, lane: spec[:lane], routes: [ Ai::Route.new(feature:, model: @family.ai_key.config_model) ])
    end
end

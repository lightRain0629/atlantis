# A family's AI usage, as Settings → AI key, the chat page and
# GET /api/v1/ai_usage show it:
#
# - platform: today's free allowance on the instance's key (Ai::Quota) and
#   what used it, by llm_usages.operation.
# - family_key: tokens on the family's own key today and over the last 30
#   days (today included), by operation, with the estimated cost where the
#   usage rows have one. Nil without a key.
#
# Days start at midnight in the family's timezone, as the quota's do.
class Ai::UsageSummary
  WINDOW_DAYS = 30

  Period = Data.define(:tokens, :requests, :estimated_cost, :by_operation)
  Operation = Data.define(:operation, :tokens, :requests, :estimated_cost)

  attr_reader :family

  def initialize(family, now: Time.current)
    @family = family
    @quota = Ai::Quota.new(family, now: now)
  end

  def platform_exempt? = @quota.exempt?
  def platform_used = @quota.used
  def platform_limit = @quota.limit
  def platform_remaining = @quota.remaining
  def resets_at = @quota.resets_at

  def platform_today
    @platform_today ||= period(LlmUsage.on_platform_key, since: @quota.day_start)
  end

  def family_key = family.ai_key

  def family_key?
    family_key.present?
  end

  def family_key_today
    @family_key_today ||= period(LlmUsage.on_family_key, since: @quota.day_start)
  end

  def family_key_last_30_days
    @family_key_last_30_days ||= period(LlmUsage.on_family_key, since: @quota.day_start - (WINDOW_DAYS - 1).days)
  end

  def to_h
    {
      platform: {
        limited: !platform_exempt?,
        used: platform_used,
        limit: platform_limit,
        remaining: platform_remaining,
        resets_at: resets_at.utc.iso8601,
        today: period_hash(platform_today)
      },
      family_key: (family_key_hash if family_key?)
    }
  end

  private
    def period(scope, since:)
      rows = scope.where(family_id: family.id, created_at: since..)
                  .group(:operation)
                  .pluck(:operation, Arel.sql("SUM(total_tokens)"), Arel.sql("COUNT(*)"), Arel.sql("SUM(estimated_cost)"))
      operations = rows.map { |name, tokens, requests, cost| Operation.new(name, tokens.to_i, requests.to_i, cost&.to_d) }
                       .sort_by { |op| [ -op.tokens, op.operation ] }
      costs = operations.filter_map(&:estimated_cost)

      Period.new(
        tokens: operations.sum(&:tokens),
        requests: operations.sum(&:requests),
        estimated_cost: (costs.sum if costs.any?),
        by_operation: operations
      )
    end

    def family_key_hash
      {
        provider: family_key.provider,
        model: family_key.model,
        features: family_key.features,
        today: period_hash(family_key_today),
        last_30_days: period_hash(family_key_last_30_days)
      }
    end

    def period_hash(period)
      {
        tokens: period.tokens,
        requests: period.requests,
        estimated_cost: period.estimated_cost&.to_f,
        by_operation: period.by_operation.map do |op|
          { operation: op.operation, tokens: op.tokens, requests: op.requests, estimated_cost: op.estimated_cost&.to_f }
        end
      }
    end
end

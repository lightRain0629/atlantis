# A family's free daily allowance of AI tokens on the platform's key
# (Setting.ai_daily_free_tokens). The day starts at midnight in the family's
# timezone, UTC when it has none. Ai::Router makes a feature unavailable
# (:quota_exceeded) once it's spent.
#
# Calls on the family's own key (`llm_usages.metadata->>'key' = 'family'`)
# don't count, and failed requests do: they cost tokens too. Families with a
# super admin aren't limited. A family with its own key is still limited for
# the features that key doesn't serve (see Ai::Router#own_key_serves?).
#
# It's a soft limit: requests already running when the allowance runs out
# finish, so a day can end slightly over it.
class Ai::Quota
  DEFAULT_DAILY_FREE_TOKENS = 60_000

  class << self
    def daily_free_tokens
      [ Setting.ai_daily_free_tokens.to_i, 0 ].max
    end

    # The family's quota, built once per request or job (Current resets
    # between them), so every router resolve doesn't sum usage again. A new
    # usage row forgets it (LlmUsage), and so does the next day.
    def for(family)
      return new(family) if family.nil?

      cache = (Current.ai_quotas ||= {})
      cached = cache[family.id]
      return cached if cached && cached.resets_at > Time.current

      cache[family.id] = new(family)
    end

    def forget(family_id)
      Current.ai_quotas&.delete(family_id)
    end
  end

  attr_reader :family

  def initialize(family, now: Time.current)
    @family = family
    @now = now
  end

  def exempt?
    return @exempt if defined?(@exempt)

    @exempt = family.nil? || family.users.super_admin.exists?
  end

  # Nil while the family isn't limited.
  def limit
    self.class.daily_free_tokens unless exempt?
  end

  # Platform-key tokens the family has used today.
  def used
    @used ||= LlmUsage.where(family_id: family.id, created_at: day_start..)
                      .where("llm_usages.metadata->>'key' IS DISTINCT FROM 'family'")
                      .sum(:total_tokens)
  end

  # Nil while the family isn't limited.
  def remaining
    [ limit - used, 0 ].max unless exempt?
  end

  def exceeded?
    !exempt? && used >= limit
  end

  # The next midnight in the family's timezone, when the allowance starts over.
  def resets_at
    day_start + 1.day
  end

  private
    def day_start
      @day_start ||= @now.in_time_zone(time_zone).beginning_of_day
    end

    def time_zone
      ActiveSupport::TimeZone[family&.timezone.to_s] || ActiveSupport::TimeZone["UTC"]
    end
end

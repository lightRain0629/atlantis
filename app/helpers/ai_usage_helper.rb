# Wording for Ai::UsageSummary figures on the AI key page and the chat page.
module AiUsageHelper
  def ai_usage_tokens(count)
    t("ai_usage.tokens", count: count, formatted: number_with_delimiter(count))
  end

  # Tokens, with the estimated cost when the usage rows have one. Takes an
  # Ai::UsageSummary::Period or Operation.
  def usage_period_text(period)
    tokens = ai_usage_tokens(period.tokens)
    return tokens if period.estimated_cost.nil?

    cost = number_to_currency(period.estimated_cost, unit: "$", precision: period.estimated_cost < 0.01 ? 4 : 2)
    t("ai_usage.tokens_with_cost", tokens: tokens, cost: cost)
  end

  def ai_usage_operation_label(operation)
    t("ai_usage.operations.#{operation}", default: operation.to_s.humanize)
  end
end

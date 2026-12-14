# The people the family tracks debts with (Counterparty) and what is open
# with each, per currency, from the debt accounts the user can see, as the
# People page shows them.
class Assistant::Function::GetPeople < Assistant::Function
  class << self
    def name
      "get_people"
    end

    def description
      <<~INSTRUCTIONS
        Lists the people the user tracks debts with, with their aliases and, per currency, how much
        that person owes the user (owes_me), how much the user owes them (i_owe) and the net
        (positive: they owe the user). Use it for "who owes me", "how much do I owe Batyr", or
        before recording a repayment. Pass `name` to look up one person by name or alias.
        To record a new debt or a repayment, use record_capture.
      INSTRUCTIONS
    end
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(
      properties: {
        name: { type: "string", description: "Optional. A name or alias to look up, ignoring case." },
        include_settled: { type: "boolean", description: "Also list people with nothing open. Defaults to false." }
      }
    )
  end

  def call(params = {})
    people = family.counterparties.order(:name)
    people = people.matching(params["name"].to_s.strip) if params["name"].present?
    balances = Counterparty.balances_by_counterparty(user.accessible_accounts.where(counterparty_id: people.select(:id)))

    rows = people.map do |person|
      open = balances.fetch(person.id, []).reject(&:settled?)
      next if open.empty? && !params["include_settled"] && params["name"].blank?

      {
        id: person.id,
        name: person.name,
        aliases: Array(person.aliases),
        balances: open.map do |balance|
          { currency: balance.currency, owes_me: balance.owed_to_me.amount.to_f, i_owe: balance.i_owe.amount.to_f, net: balance.net.amount.to_f }
        end
      }
    end.compact

    { success: true, people: rows }
  end
end

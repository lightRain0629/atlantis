# What a capture parser knows about the family: today's date, the user's own
# accounts (and which one is the everyday account per currency), categories,
# people with their open debts and the latest manual rates. The LLM parser sends #to_h with its
# prompt; phones fetch #for_device (with the history index their rules tier
# matches against) from GET /api/v1/captures/context and cache it by #version.
class Capture::ParseContext
  MAX_RATES = 20
  MAX_CATEGORIES = 200
  MAX_HISTORY = 200
  HISTORY_WINDOW = 90.days

  attr_reader :family, :user

  def initialize(family:, user:)
    @family = family
    @user = user
  end

  def timezone = family.timezone.presence || "UTC"

  def today = Time.current.in_time_zone(timezone).to_date

  def to_h
    {
      today: today.iso8601,
      timezone: timezone,
      family_currency: family.currency,
      accounts: accounts.map { |a| account_row(a) },
      categories: categories.map { |c| { id: c.id, name: c.name } },
      counterparties: counterparties.map { |c| counterparty_row(c) },
      rates: manual_rates
    }
  end

  def for_device
    @for_device ||= to_h.merge(history: history)
  end

  # Changes whenever anything in #for_device does, today's date included, and
  # only then: every list has a total order, so equal data hashes the same.
  def version
    @version ||= Digest::SHA256.hexdigest(for_device.to_json)
  end

  # The accounts the person can record into (owned, or shared with full
  # control), so a parsed operation never names one confirm would refuse. A
  # counterparty's debt accounts are reached through `counterparty`, not
  # picked as an account.
  def accounts
    @accounts ||= begin
      scope = family.accounts.visible.writable_by(user)
      scope = scope.where(counterparty_id: nil) if Account.column_names.include?("counterparty_id")
      scope.order(:name, :id).to_a
    end
  end

  def categories
    @categories ||= family.categories.order(:name, :id).limit(MAX_CATEGORIES).to_a
  end

  def counterparties
    @counterparties ||= family.respond_to?(:counterparties) ? family.counterparties.order(:name, :id).to_a : []
  end

  # What is still owed with a person, per currency, from the debt accounts the
  # user can see: direction "owes_me" when they owe the family, "i_owe" when
  # the family owes them. Settled currencies are left out.
  def open_debts(counterparty)
    debt_balances.fetch(counterparty.id, []).reject(&:settled?).map do |balance|
      { currency: balance.currency, direction: balance.net.positive? ? "owes_me" : "i_owe", amount: balance.net.amount.abs }
    end
  end

  # Per currency, the account everyday spending comes from: a depository
  # account named like "cash", else the first depository account, else (for a
  # currency only held elsewhere, like USDT on an exchange) its first asset account.
  def everyday_account_ids
    @everyday_account_ids ||= accounts.reject { |a| a.classification == "liability" }
                                      .group_by(&:currency)
                                      .values
                                      .map { |list| everyday_in(list).id }
  end

  def everyday_in(accounts)
    depository = accounts.select { |a| a.accountable_type == "Depository" }
    depository.find { |a| a.name.match?(/cash|наличн|nagt/i) } || depository.first || accounts.first
  end

  def everyday_account_for(currency)
    return if currency.blank?

    accounts.find { |a| everyday_account_ids.include?(a.id) && a.currency == currency }
  end

  # Names of the person's recent ordinary transactions, most frequent first,
  # each with the category and account it most often went to.
  def history
    @history ||= history_rows.uniq { |row| row[:name].downcase }.first(MAX_HISTORY)
  end

  private
    def counterparty_row(counterparty)
      row = { name: counterparty.name, aliases: Array(counterparty.try(:aliases)) }
      debts = open_debts(counterparty)
      row[:open_debts] = debts.map { |debt| debt.merge(amount: debt[:amount].to_s("F")) } if debts.any?
      row
    end

    def debt_balances
      @debt_balances ||= if counterparties.any? && defined?(Counterparty::Balances)
        Counterparty.balances_by_counterparty(family.accounts.accessible_by(user))
      else
        {}
      end
    end

    def account_row(account)
      {
        id: account.id,
        name: account.name,
        type: account.accountable_type,
        currency: account.currency,
        everyday: everyday_account_ids.include?(account.id)
      }
    end

    def manual_rates
      return [] unless defined?(ManualExchangeRate)

      ManualExchangeRate.order(date: :desc, from_currency: :asc, to_currency: :asc, id: :asc).limit(MAX_RATES).map do |rate|
        { from: rate.from_currency, to: rate.to_currency, rate: rate.rate.to_s, since: rate.date.iso8601 }
      end
    end

    def history_rows
      return [] if accounts.empty?

      Entry.joins("INNER JOIN transactions ON transactions.id = entries.entryable_id")
           .where(entryable_type: "Transaction", account_id: accounts.map(&:id), excluded: false)
           .where(date: (today - HISTORY_WINDOW)..today)
           .where(transactions: { kind: "standard" })
           .where.not(name: [ nil, "" ])
           .group("entries.name", "transactions.category_id", "entries.account_id")
           .order(Arel.sql("COUNT(*) DESC, MAX(entries.date) DESC, entries.name, transactions.category_id IS NULL, transactions.category_id, entries.account_id"))
           .limit(MAX_HISTORY * 3)
           .pluck("entries.name", "transactions.category_id", "entries.account_id", Arel.sql("COUNT(*)"), Arel.sql("MAX(entries.date)"),
                  Arel.sql("(ARRAY_AGG(entries.amount ORDER BY entries.date DESC, entries.created_at DESC))[1]"),
                  Arel.sql("(ARRAY_AGG(entries.currency ORDER BY entries.date DESC, entries.created_at DESC))[1]"))
           .map do |name, category_id, account_id, count, last_date, last_amount, last_currency|
             # The latest amount, for one-tap presets; a positive entry amount is money out.
             { name: name, category_id: category_id, account_id: account_id, count: count, last_used: last_date.iso8601,
               kind: last_amount.positive? ? "expense" : "income", amount: last_amount.abs.to_s("F"), currency: last_currency }
           end
    end
end

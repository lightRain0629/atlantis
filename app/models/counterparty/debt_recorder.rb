# Records money borrowed from, lent to, repaid to or collected from a person,
# as a transfer between one of the family's own accounts and the person's
# debt account in the debt's currency (created when missing):
#
#   borrow        person's Loan       -> account   (the family owes more)
#   lend          account             -> person's OtherAsset (they owe more)
#   repay_debt    account             -> person's Loan       (the family owes less)
#   collect_debt  person's OtherAsset -> account   (they owe less)
#
# `amount` is in `currency`, the debt's currency. When `account` holds another
# currency, `rate` is the price of one unit of `currency` in the account's
# currency; without it the rate table for `date` is used.
#
# Returns the transfer's entries, outflow first. Calling again with the same
# `idempotency_key` and the same request returns the entries the first call
# created; the same key with a different request raises IdempotencyMismatch.
class Counterparty::DebtRecorder
  KINDS = %w[borrow lend repay_debt collect_debt].freeze

  Error = Class.new(StandardError)
  IdempotencyMismatch = Class.new(Error)

  Plan = Data.define(:source, :destination, :date, :source_amount, :destination_amount, :exchange_rate)

  def initialize(family:)
    @family = family
  end

  def call(kind:, account:, counterparty:, amount:, currency:, date:, notes: nil, rate: nil, idempotency_key: nil)
    kind = kind.to_s
    raise error(:unknown_kind, kind: kind) unless KINDS.include?(kind)
    raise error(:foreign_account) unless account&.family_id == family.id
    raise error(:debt_account) if account.counterparty_debt?

    amount = positive_decimal!(amount, :amount)
    rate = positive_decimal!(rate, :rate) unless rate.blank?
    currency = parse_currency!(currency)
    date = parse_date!(date)
    idempotency_key = idempotency_key.presence

    Counterparty.transaction do
      counterparty = resolve_counterparty(counterparty)
      debt_account = find_or_create_debt_account(counterparty, kind, currency, owner: account.owner, date: date)
      source, destination = from_person?(kind) ? [ debt_account, account ] : [ account, debt_account ]
      plan = plan_transfer(source, destination, amount: amount, currency: currency, rate: rate, date: date)

      if idempotency_key && (entries = existing_entries(plan, idempotency_key))
        next entries
      end

      transfer = Transfer::Creator.new(
        family: family,
        source_account_id: plan.source.id,
        destination_account_id: plan.destination.id,
        date: plan.date,
        amount: plan.source_amount,
        exchange_rate: plan.exchange_rate,
        idempotency_key: idempotency_key
      ).create

      entries = [ transfer.outflow_transaction.entry, transfer.inflow_transaction.entry ]
      entries.each { |entry| entry.update!(notes: notes) } if notes.present?
      entries
    end
  rescue Transfer::Creator::StaleIdempotencyKeyError
    # The key is already on one of this source account's entries, for a
    # record that doesn't match this request.
    raise error(:idempotency_mismatch, klass: IdempotencyMismatch)
  end

  private
    attr_reader :family

    def error(key, klass: Error, **options)
      klass.new(I18n.t("counterparty.debt_recorder.errors.#{key}", **options))
    end

    def from_person?(kind)
      kind.in?(%w[borrow collect_debt])
    end

    def positive_decimal!(value, name)
      attribute = I18n.t("counterparty.debt_recorder.attributes.#{name}")
      decimal = begin
        BigDecimal(value.to_s)
      rescue ArgumentError
        raise error(:not_a_number, attribute: attribute)
      end
      raise error(:not_positive, attribute: attribute) unless decimal.positive?
      decimal
    end

    def parse_currency!(currency)
      Money::Currency.new(currency).iso_code
    rescue Money::Currency::UnknownCurrencyError
      raise error(:unknown_currency, currency: currency)
    end

    def parse_date!(date)
      date.is_a?(Date) ? date : Date.iso8601(date.to_s)
    rescue Date::Error
      raise error(:invalid_date, date: date)
    end

    def resolve_counterparty(counterparty)
      if counterparty.is_a?(Counterparty)
        raise error(:foreign_counterparty) unless counterparty.family_id == family.id
        return counterparty
      end

      attributes = counterparty.to_h.symbolize_keys
      return family.counterparties.find(attributes[:id]) if attributes[:id].present?

      name = attributes[:name].to_s.squish
      raise error(:name_required) if name.blank?

      family.counterparties.matching(name).first || create_counterparty(name)
    end

    # Two first-time calls with the same new name can both miss the lookup;
    # the loser's insert fails on the unique index (or the uniqueness check,
    # once the winner has committed), so it re-reads the winner's row. The
    # savepoint keeps that failure from aborting the caller's transaction.
    def create_counterparty(name)
      Counterparty.transaction(requires_new: true) { family.counterparties.create!(name: name) }
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      family.counterparties.matching(name).first || raise
    end

    def find_or_create_debt_account(counterparty, kind, currency, owner:, date:)
      # Serializes callers recording against the same person, so two of them
      # can't each create the person's account in this currency.
      counterparty.lock!

      accountable_type = kind.in?(%w[borrow repay_debt]) ? "Loan" : "OtherAsset"
      existing = counterparty.accounts.visible.find_by(accountable_type: accountable_type, currency: currency)
      return existing.tap { |account| keep_opening_anchor_before(account, date) } if existing

      Account.create_and_sync(
        {
          family: family,
          owner: owner,
          counterparty: counterparty,
          name: counterparty.debt_account_name(accountable_type, currency),
          balance: 0,
          currency: currency,
          accountable_type: accountable_type,
          accountable_attributes: accountable_type == "Loan" ? { subtype: "other" } : {}
        },
        skip_initial_sync: true,
        opening_balance_date: [ date.prev_day, 2.years.ago.to_date ].min
      )
    end

    # The zero opening anchor resets the balance on its date, so a debt dated
    # on or before it would be dropped from the balance. Move the anchor back.
    def keep_opening_anchor_before(account, date)
      return unless account.has_opening_anchor? && date <= account.opening_anchor_date

      result = Account::OpeningBalanceManager.new(account).set_opening_balance(balance: account.opening_anchor_balance, date: date.prev_day)
      raise Error, result.error if result.error
    end

    # What the transfer moves on each side. Money leaving an account in
    # another currency is sized in that currency: convert, and pass the rate
    # that turns it back into exactly the debt's amount.
    def plan_transfer(source, destination, amount:, currency:, rate:, date:)
      if source.currency == currency
        destination_amount = Money.new(amount, currency).exchange_to(destination.currency, date: date, custom_rate: rate).amount
        Plan.new(source: source, destination: destination, date: date, source_amount: amount, destination_amount: destination_amount, exchange_rate: rate)
      else
        converted = Money.new(amount, currency).exchange_to(source.currency, date: date, custom_rate: rate).amount
        converted = converted.round(Money::Currency.new(source.currency).default_precision)
        Plan.new(source: source, destination: destination, date: date, source_amount: converted, destination_amount: amount, exchange_rate: amount / converted)
      end
    end

    # Transfer::Creator puts the bare key on the outflow leg. Looked up across
    # the family, so a key reused for another kind (whose outflow sits on a
    # different account) is caught too.
    def existing_entries(plan, idempotency_key)
      entry = Entry.joins(:account).where(accounts: { family_id: family.id })
        .order(:created_at).find_by(idempotency_key: idempotency_key)
      return unless entry

      transfer = entry.entryable.try(:transfer)
      raise error(:idempotency_mismatch, klass: IdempotencyMismatch) unless transfer && matches?(transfer, plan)

      [ transfer.outflow_transaction.entry, transfer.inflow_transaction.entry ]
    end

    # Stored amounts have four decimal places.
    def matches?(transfer, plan)
      outflow = transfer.outflow_transaction.entry
      inflow = transfer.inflow_transaction.entry

      outflow.account_id == plan.source.id &&
        inflow.account_id == plan.destination.id &&
        outflow.date == plan.date &&
        outflow.amount == plan.source_amount.round(4) &&
        inflow.amount == -plan.destination_amount.round(4)
    end
end

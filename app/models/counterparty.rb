# A person the family borrows from or lends to. What is owed sits in debt
# accounts (see Account::CounterpartyDebt), at most one of each kind per
# currency: a Loan for what the family owes them, an OtherAsset for what they
# owe the family.
class Counterparty < ApplicationRecord
  include Counterparty::Balances

  belongs_to :family
  has_many :accounts, dependent: :restrict_with_error

  normalizes :name, with: ->(name) { name.squish }
  normalizes :aliases, with: ->(aliases) { Array(aliases).map { |a| a.to_s.squish }.compact_blank.uniq }

  validates :name, presence: true
  validates :name, uniqueness: { scope: :family_id, case_sensitive: false }

  after_update :rename_debt_accounts, if: :saved_change_to_name?

  scope :alphabetically, -> { order(Arel.sql("lower(counterparties.name)")) }

  class << self
    # Case-insensitive match on the name or any alias.
    def matching(name)
      key = name.to_s.squish.downcase
      return none if key.blank?

      where("lower(counterparties.name) = :key OR :key = ANY(SELECT lower(a) FROM unnest(counterparties.aliases) a)", key: key)
    end

    def search(query)
      pattern = "%#{sanitize_sql_like(query.to_s.squish.downcase)}%"
      where("lower(counterparties.name) LIKE :pattern OR array_to_string(counterparties.aliases, ' ') ILIKE :pattern", pattern: pattern)
    end
  end

  # One alias per line or comma, for the form.
  def aliases_text
    aliases.join(", ")
  end

  def aliases_text=(text)
    self.aliases = text.to_s.split(/[,\n]/)
  end

  def payable_account(currency)
    debt_account("Loan", currency)
  end

  def receivable_account(currency)
    debt_account("OtherAsset", currency)
  end

  # The name a debt account gets when it's created, in the family's locale.
  def debt_account_name(accountable_type, currency, name: self.name)
    key = accountable_type == "Loan" ? "payable" : "receivable"
    I18n.t("counterparty.debt_accounts.#{key}", name: name, currency: currency, locale: family.locale)
  end

  # Clears what is owed in `currency`, from balances computed from entries
  # (not the synced column, which lags behind a debt recorded just now).
  #
  # `amount` is what moves through `account`, at most the net outstanding;
  # blank means all of it. A full settlement first nets the two debt accounts
  # against each other when both sides owe something, so both end at zero; a
  # partial one only moves `amount`. Returns the entries created. With an
  # `idempotency_key` already used for a settlement, returns its entries.
  def settle!(currency:, account:, date: Date.current, amount: nil, rate: nil, idempotency_key: nil)
    idempotency_key = idempotency_key.presence

    transaction do
      lock!

      if idempotency_key && (entries = settlement_entries(idempotency_key)).any?
        next entries
      end

      receivable = receivable_account(currency)
      payable = payable_account(currency)
      owed_to_me = receivable ? self.class.current_balance(receivable) : 0
      i_owe = payable ? self.class.current_balance(payable) : 0
      net = owed_to_me - i_owe
      offset = [ owed_to_me, i_owe ].min

      raise settle_error(:nothing_to_settle, currency: currency) if net.zero? && !offset.positive?

      amount = parse_settle_amount(amount)
      if amount
        raise settle_error(:settle_amount_not_positive) unless amount.positive?
        raise settle_error(:settle_amount_exceeds_outstanding, outstanding: Money.new(net.abs, currency).format) if amount > net.abs
      end

      entries = []

      if (amount.nil? || amount == net.abs) && offset.positive?
        transfer = Transfer::Creator.new(
          family: family, source_account_id: receivable.id, destination_account_id: payable.id,
          date: date, amount: offset, idempotency_key: idempotency_key && "#{idempotency_key}:offset"
        ).create
        entries += [ transfer.outflow_transaction.entry, transfer.inflow_transaction.entry ]
      end

      unless net.zero?
        entries += Counterparty::DebtRecorder.new(family: family).call(
          kind: net.positive? ? "collect_debt" : "repay_debt",
          account: account, counterparty: self, currency: currency, date: date, rate: rate,
          amount: amount || net.abs, idempotency_key: idempotency_key && "#{idempotency_key}:payment"
        )
      end

      entries
    end
  end

  private
    def debt_account(accountable_type, currency)
      accounts.visible.find_by(accountable_type: accountable_type, currency: currency)
    end

    def parse_settle_amount(amount)
      BigDecimal(amount.to_s) if amount.present?
    rescue ArgumentError
      raise settle_error(:settle_amount_not_positive)
    end

    def settle_error(key, **options)
      Counterparty::DebtRecorder::Error.new(I18n.t("counterparty.debt_recorder.errors.#{key}", **options))
    end

    # The settlement's legs on this person's accounts carry the key with a
    # role suffix (see #settle! and Transfer::Creator's leg suffixes).
    def settlement_entries(idempotency_key)
      keys = %w[offset payment].flat_map { |role| [ "#{idempotency_key}:#{role}", "#{idempotency_key}:#{role}-inflow" ] }
      transfers = Entry.where(account_id: accounts.select(:id), idempotency_key: keys)
        .filter_map { |entry| entry.entryable.try(:transfer) }.uniq.sort_by(&:created_at)

      transfers.flat_map { |transfer| [ transfer.outflow_transaction.entry, transfer.inflow_transaction.entry ] }
    end

    # Accounts still carrying the name they were created with follow the
    # person's new name; ones the user renamed keep theirs.
    def rename_debt_accounts
      accounts.find_each do |account|
        next unless account.name == debt_account_name(account.accountable_type, account.currency, name: name_before_last_save)

        account.update!(name: debt_account_name(account.accountable_type, account.currency))
      end
    end
end

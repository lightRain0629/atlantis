# A debt account belongs to one person (Counterparty) and holds what is owed
# in one currency: a Loan is what the family owes them, an OtherAsset what
# they owe the family. Both move only through transfers with the family's
# own accounts (Counterparty::DebtRecorder).
module Account::CounterpartyDebt
  extend ActiveSupport::Concern

  DEBT_ACCOUNTABLE_TYPES = %w[Loan OtherAsset].freeze

  included do
    belongs_to :counterparty, optional: true

    validates :accountable_type, inclusion: { in: DEBT_ACCOUNTABLE_TYPES }, if: :counterparty_debt?
    validate :counterparty_belongs_to_family, if: :counterparty_debt?

    scope :counterparty_debts, -> { where.not(counterparty_id: nil) }
    scope :without_counterparty_debts, -> { where(counterparty_id: nil) }
  end

  def counterparty_debt?
    counterparty_id.present?
  end

  # Other non-cash accounts are valued only by valuations. A loan's principal,
  # and a person's receivable, move with every payment in or out as well.
  def non_cash_balance_follows_transactions?
    loan? || (other_asset? && counterparty_debt?)
  end

  private
    def counterparty_belongs_to_family
      errors.add(:counterparty, :invalid) unless counterparty&.family_id == family_id
    end
end

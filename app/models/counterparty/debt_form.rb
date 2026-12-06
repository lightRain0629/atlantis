# Backs the People screen's "record" and "settle" dialogs, so they validate
# and re-render like a model form. Recording goes through
# Counterparty::DebtRecorder, settling through Counterparty#settle!.
class Counterparty::DebtForm
  include ActiveModel::Model
  include ActiveModel::Attributes

  SETTLE = "settle".freeze

  attribute :kind, :string
  attribute :cash_account_id, :string
  attribute :amount, :decimal
  attribute :currency, :string
  attribute :date, :date
  attribute :rate, :decimal
  attribute :notes, :string
  attribute :idempotency_key, :string

  validates :kind, inclusion: { in: Counterparty::DebtRecorder::KINDS + [ SETTLE ] }
  validates :cash_account_id, :currency, :date, presence: true
  validates :amount, numericality: { greater_than: 0 }, unless: :settle?
  validates :amount, numericality: { greater_than: 0 }, allow_nil: true, if: :settle?
  validates :rate, numericality: { greater_than: 0 }, allow_nil: true

  attr_reader :entries

  def self.model_name
    ActiveModel::Name.new(self, nil, "Debt")
  end

  def settle?
    kind == SETTLE
  end

  # `accounts`: the accounts the user may move money through. Debt accounts
  # the record would touch must be writable by `user` too.
  def submit(counterparty:, accounts:, user:)
    return false unless valid?

    account = accounts.find_by(id: cash_account_id)
    return fail_with(:cash_account_id, :invalid) unless account
    return fail_with(:base, :not_authorized) unless debt_accounts_writable?(counterparty, user)

    @entries = if settle?
      counterparty.settle!(currency: currency, account: account, date: date, amount: amount, rate: rate, idempotency_key: idempotency_key)
    else
      Counterparty::DebtRecorder.new(family: counterparty.family).call(
        kind: kind, account: account, counterparty: counterparty, amount: amount, currency: currency,
        date: date, notes: notes.presence, rate: rate, idempotency_key: idempotency_key.presence
      )
    end
    true
  rescue Money::ConversionError
    fail_with(:rate, :unavailable)
  rescue Counterparty::DebtRecorder::Error, Transfer::Creator::StaleIdempotencyKeyError, ActiveRecord::RecordInvalid => e
    errors.add(:base, e.message)
    false
  end

  private
    def fail_with(attribute, type)
      errors.add(attribute, type)
      false
    end

    def debt_accounts_writable?(counterparty, user)
      touched = case kind
      when SETTLE then [ counterparty.payable_account(currency), counterparty.receivable_account(currency) ]
      when "borrow", "repay_debt" then [ counterparty.payable_account(currency) ]
      else [ counterparty.receivable_account(currency) ]
      end

      touched.compact.all? { |account| AccountPolicy.new(user, account).permits?(:write) }
    end
end

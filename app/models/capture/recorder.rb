# Creates the records for a capture's resolved operations. The caller wraps
# #record! in one database transaction, so a failing operation saves nothing.
# Every entry gets an idempotency key derived from "capture:<id>:<index>".
class Capture::Recorder
  # The one place debt kinds are dispatched, to A3's Counterparty::DebtRecorder:
  #   Counterparty::DebtRecorder.new(family:).call(kind:, account:, counterparty:,
  #     amount:, currency:, date:, notes:, rate:, idempotency_key:) # => [Entry, Entry]
  # Both it and its Error class are looked up at runtime, so this works before
  # A3 is merged; until then debt kinds are refused.
  def self.debt_recorder
    "Counterparty::DebtRecorder".safe_constantize
  end

  def self.debt_recorder_error
    "Counterparty::DebtRecorder::Error".safe_constantize
  end

  # Every entry #record! created. rule_entries are those of expense and income
  # operations, which run the family's "apply immediately" rules as
  # hand-entered transactions do.
  attr_reader :entries, :rule_entries

  def initialize(capture, resolved_operations)
    @capture = capture
    @resolved_operations = resolved_operations
    @entries = []
    @rule_entries = []
  end

  def record!
    @entries = resolved_operations.flat_map do |resolved|
      record(resolved)
    rescue ActiveRecord::RecordInvalid => e
      raise invalid(resolved, e.record.errors.full_messages.to_sentence)
    rescue Money::ConversionError, ArgumentError, Transfer::Creator::StaleIdempotencyKeyError => e
      raise invalid(resolved, e.message)
    rescue ActiveRecord::RangeError
      # Validation bounds amounts; this catches a product (amount × rate) too big to store.
      raise invalid(resolved, "is too large to save")
    rescue StandardError => e
      raise unless debt_recorder_error?(e)

      raise invalid(resolved, e.message)
    end
  end

  private
    attr_reader :capture, :resolved_operations

    def family = capture.family

    def debt_recorder_error?(error)
      error_class = self.class.debt_recorder_error
      error_class.present? && error.is_a?(error_class)
    end

    def record(resolved)
      operation = resolved.operation

      if operation.transaction_kind?
        record_transaction(resolved)
      elsif operation.transfer_kind?
        record_transfer(resolved)
      else
        record_debt(resolved)
      end
    end

    def record_transaction(resolved)
      operation = resolved.operation
      key = operation.idempotency_key(capture)

      entry = resolved.account.entries.find_by(idempotency_key: key) || create_transaction_entry(resolved, key)
      rule_entries << entry
      entries = [ entry ]

      if operation.fee
        fee_key = "#{key}-fee"
        entries << (resolved.account.entries.find_by(idempotency_key: fee_key) || create_fee_entry(resolved, fee_key))
      end

      entries
    end

    def create_transaction_entry(resolved, key)
      operation = resolved.operation
      transaction_attributes = {
        category_id: resolved.category&.id,
        merchant_id: resolved.merchant&.id,
        tag_ids: resolved.tags.map(&:id)
      }
      if operation.rate && operation.currency != resolved.account.currency
        transaction_attributes[:exchange_rate] = operation.rate
      end

      entry = resolved.account.entries.create!(
        name: entry_name(resolved),
        date: operation.date,
        amount: operation.kind == "income" ? -operation.amount : operation.amount,
        currency: operation.currency,
        notes: operation.notes,
        idempotency_key: key,
        entryable_type: "Transaction",
        entryable_attributes: transaction_attributes
      )
      entry.lock_saved_attributes!
      entry.transaction.lock_attr!(:tag_ids) if entry.transaction.tags.any?
      entry
    end

    def create_fee_entry(resolved, key)
      fee = resolved.operation.fee

      operation = resolved.operation
      transaction_attributes = { category_id: fees_category.id }
      # A fee in the operation's currency converts at the operation's rate, as the main entry does.
      if operation.rate && fee[:currency] == operation.currency && fee[:currency] != resolved.account.currency
        transaction_attributes[:exchange_rate] = operation.rate
      end

      resolved.account.entries.create!(
        name: I18n.with_locale(capture.effective_locale) { I18n.t("captures.fee_name", name: entry_name(resolved)) },
        date: operation.date,
        amount: fee[:amount],
        currency: fee[:currency],
        idempotency_key: key,
        entryable_type: "Transaction",
        entryable_attributes: transaction_attributes
      )
    end

    def record_transfer(resolved)
      operation = resolved.operation

      transfer = Transfer::Creator.new(
        family: family,
        source_account_id: resolved.account.id,
        destination_account_id: resolved.to_account.id,
        date: operation.date,
        amount: operation.amount,
        exchange_rate: exchange_rate(resolved),
        source_fee_amount: source_fee_amount(resolved),
        tag_ids: resolved.tags.map(&:id),
        idempotency_key: operation.idempotency_key(capture)
      ).create
      transfer.update!(notes: operation.notes) if operation.notes.present? && transfer.notes.blank?
      legs = [ transfer.outflow_transaction.entry, transfer.inflow_transaction.entry ]
      rename(legs, operation.name)

      [ *legs, *transfer.fee_transactions.map(&:entry) ]
    end

    def record_debt(resolved)
      operation = resolved.operation
      recorder = self.class.debt_recorder
      raise Capture::UnsupportedKindError, "#{operation.kind} operations can't be saved yet" unless recorder

      party = operation.counterparty
      entries = recorder.new(family: family).call(
        kind: operation.kind,
        account: resolved.account,
        counterparty: party[:id] ? { id: party[:id] } : { name: party[:name] },
        amount: operation.amount,
        currency: operation.currency,
        date: operation.date,
        notes: operation.notes,
        rate: operation.rate,
        idempotency_key: operation.idempotency_key(capture)
      )
      rename(entries, operation.name)
      Array(entries)
    end

    # The operation's name, when given, replaces the generated "Transfer to …" names.
    def rename(entries, name)
      return if name.blank?

      Array(entries).each { |entry| entry.update!(name: name) unless entry.name == name }
    end

    # Units of the destination currency per unit of the source currency, as
    # Transfer::Creator expects. to_amount is what actually arrived, so it wins.
    def exchange_rate(resolved)
      operation = resolved.operation
      return nil unless operation.kind == "exchange"

      operation.to_amount ? operation.to_amount.div(operation.amount, 20) : operation.rate
    end

    # Transfer::Creator charges the source fee in the source account's currency.
    def source_fee_amount(resolved)
      fee = resolved.operation.fee
      return nil unless fee

      source_currency = resolved.account.currency
      return fee[:amount] if fee[:currency] == source_currency

      rate = exchange_rate(resolved)
      if rate && fee[:currency] == resolved.to_account.currency
        (fee[:amount] / rate).round(4)
      else
        Money.new(fee[:amount], fee[:currency]).exchange_to(source_currency, date: resolved.operation.date).amount.round(4)
      end
    end

    def entry_name(resolved)
      resolved.operation.name || resolved.category&.name ||
        I18n.with_locale(capture.effective_locale) { I18n.t("captures.kinds.#{resolved.operation.kind}") }
    end

    def fees_category
      @fees_category ||= family.categories.find_or_create_by!(name: I18n.t("models.category.defaults.fees"))
    end

    def invalid(resolved, message)
      Capture::InvalidError.new("Operation #{resolved.operation.index} could not be saved", errors: [ resolved.operation.error("record", message) ])
    end
end

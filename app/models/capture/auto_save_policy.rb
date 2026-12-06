# Decides whether a parsed capture is saved without asking. All thresholds live
# here; per-family overrides can replace the constants later.
class Capture::AutoSavePolicy
  MIN_CONFIDENCE = 0.85
  RECURRING_LOOKBACK = 90.days
  RECURRING_MIN_MATCHES = 3
  RECURRING_AMOUNT_TOLERANCE = 0.5
  # Largest amount per operation that may be saved without asking. Other
  # currencies are compared with the USD limit after conversion.
  AMOUNT_LIMITS = { "TMT" => 500, "USD" => 50 }.freeze
  LIMIT_FALLBACK_CURRENCY = "USD"
  USER_PREFERENCE_KEY = "capture_auto_save"

  def self.user_enabled?(user)
    preference = user.preferences&.dig(USER_PREFERENCE_KEY)
    preference.nil? ? user.admin? : ActiveModel::Type::Boolean.new.cast(preference)
  end

  def initialize(capture)
    @capture = capture
  end

  def auto_save?
    operations = capture.operation_objects

    capture.mode == "auto" &&
      self.class.user_enabled?(capture.user) &&
      capture.questions.empty? &&
      operations.any? &&
      operations.all? { |operation| operation_qualifies?(operation) }
  end

  # Whether the family regularly records this kind of transaction: at least
  # RECURRING_MIN_MATCHES entries in the lookback window with the same account,
  # category, currency and direction, and this amount within the tolerance of
  # their median.
  def recurring_match(operation)
    no_match = { "matched" => false, "similar_count" => 0, "pattern" => nil }
    return no_match unless operation.transaction_kind? && operation.amount && operation.currency
    return no_match unless UuidFormat.valid?(operation.account_id) && UuidFormat.valid?(operation.category_id)

    account = capture.family.accounts.find_by(id: operation.account_id)
    category = capture.family.categories.find_by(id: operation.category_id)
    return no_match unless account && category

    amounts = similar_amounts(operation, account, category)
    return no_match.merge("similar_count" => amounts.size) if amounts.empty?

    median = median(amounts)
    {
      "matched" => amounts.size >= RECURRING_MIN_MATCHES && (operation.amount - median).abs <= median * RECURRING_AMOUNT_TOLERANCE,
      "similar_count" => amounts.size,
      "pattern" => [ category.name, account.name, "#{amount_range(amounts)} #{operation.currency}" ].join(" · ")
    }
  end

  private
    attr_reader :capture

    def operation_qualifies?(operation)
      operation.transaction_kind? &&
        operation.shape_errors(today: capture.family.local_date).empty? &&
        operation.confidence.to_f >= MIN_CONFIDENCE &&
        recurring_match(operation)["matched"] &&
        within_amount_limit?(operation)
    end

    # The fee counts towards the cap: it's money the person didn't confirm either.
    def within_amount_limit?(operation)
      total = operation.amount + fee_in_operation_currency(operation)
      if (limit = AMOUNT_LIMITS[operation.currency])
        return total <= limit
      end

      converted = Money.new(total, operation.currency)
                       .exchange_to(LIMIT_FALLBACK_CURRENCY, date: operation.date, custom_rate: nil)
      converted.amount <= AMOUNT_LIMITS.fetch(LIMIT_FALLBACK_CURRENCY)
    rescue Money::ConversionError
      false
    end

    def fee_in_operation_currency(operation)
      fee = operation.fee
      return 0 unless fee
      return fee[:amount] if fee[:currency] == operation.currency

      Money.new(fee[:amount], fee[:currency]).exchange_to(operation.currency, date: operation.date, custom_rate: nil).amount
    end

    def similar_amounts(operation, account, category)
      date = operation.date || capture.family.local_date
      scope = account.entries
                     .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id AND entries.entryable_type = 'Transaction'")
                     .where(transactions: { category_id: category.id })
                     .where(currency: operation.currency, excluded: false, date: (date - RECURRING_LOOKBACK)..date)
      scope = operation.kind == "income" ? scope.where("entries.amount < 0") : scope.where("entries.amount > 0")
      scope.pluck(:amount).map(&:abs)
    end

    def median(values)
      sorted = values.sort
      mid = sorted.size / 2
      sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    end

    def amount_range(amounts)
      [ amounts.min, amounts.max ].uniq.map { |value| format_amount(value) }.join("–")
    end

    def format_amount(value)
      value.frac.zero? ? value.to_i.to_s : value.round(2).to_s("F")
    end
end

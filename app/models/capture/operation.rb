# One operation of a capture, read from its stored hash (string keys, the
# Operation shape in docs/personal/capture-api.md). Readers are lenient: a
# draft may hold whatever the parser produced, and #shape_errors says what is
# still missing before it can be confirmed.
class Capture::Operation
  TRANSACTION_KINDS = %w[expense income].freeze
  TRANSFER_KINDS = %w[transfer exchange].freeze
  DEBT_KINDS = %w[borrow lend repay_debt collect_debt].freeze
  KINDS = (TRANSACTION_KINDS + TRANSFER_KINDS + DEBT_KINDS).freeze

  STORED_ATTRIBUTES = %w[
    kind amount currency account_id to_account_id to_amount rate fee counterparty
    category_id merchant_id tag_ids date name notes confidence recurring_match
    summary explanation to_amount_estimated
  ].freeze

  SCALAR_ATTRIBUTES = %w[
    kind amount currency account_id to_account_id to_amount rate category_id merchant_id
    date name notes confidence
  ].freeze

  # Fields an operation kind has no use for. Sending one is a 422 rather than
  # silently dropping it, so the client knows it wasn't saved.
  UNSUPPORTED_ATTRIBUTES = {
    "transfer" => %w[category_id merchant_id to_amount],
    "exchange" => %w[category_id merchant_id],
    "debt" => %w[to_account_id to_amount category_id merchant_id tag_ids fee]
  }.freeze

  MAX_NAME_LENGTH = 255
  # entries.amount is numeric(19,4).
  MAX_AMOUNT_SCALE = 4
  MAX_INTEGER_DIGITS = 15
  MAX_RATE_SCALE = 12
  MAX_FUTURE = 1.year
  MAX_PAST = 10.years

  attr_reader :index, :attributes

  # "Trust Wallet (USDT)", or just the name when it already ends with its currency ("Cash (TMT)").
  def self.account_with_currency(account)
    suffix = "(#{account.currency})"
    account.name.end_with?(suffix) ? account.name : "#{account.name} #{suffix}"
  end

  def initialize(raw, index:)
    @index = index
    raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
    @object = raw.is_a?(Hash)
    @attributes = @object ? raw.deep_stringify_keys.slice(*STORED_ATTRIBUTES) : {}
  end

  def kind = attributes["kind"].to_s
  def transaction_kind? = TRANSACTION_KINDS.include?(kind)
  def transfer_kind? = TRANSFER_KINDS.include?(kind)
  def debt_kind? = DEBT_KINDS.include?(kind)

  def amount = positive_decimal(attributes["amount"])
  def to_amount = positive_decimal(attributes["to_amount"])
  def rate = positive_decimal(attributes["rate"])
  def currency = attributes["currency"].to_s.strip.upcase.presence
  def account_id = attributes["account_id"].presence&.to_s
  def to_account_id = attributes["to_account_id"].presence&.to_s
  def category_id = attributes["category_id"].presence&.to_s
  def merchant_id = attributes["merchant_id"].presence&.to_s
  def tag_ids = (attributes["tag_ids"].is_a?(Array) ? attributes["tag_ids"] : []).map(&:to_s).reject(&:blank?).uniq
  def name = attributes["name"].to_s.strip.presence
  def notes = attributes["notes"].presence&.to_s

  def date
    value = attributes["date"]
    value.is_a?(Date) ? value : Date.iso8601(value.to_s)
  rescue Date::Error
    nil
  end

  def confidence
    Float(attributes["confidence"])
  rescue ArgumentError, TypeError
    nil
  end

  def fee
    raw = attributes["fee"]
    return nil unless raw.is_a?(Hash) && raw["amount"].present?

    { amount: positive_decimal(raw["amount"]), currency: (raw["currency"].presence || currency).to_s.strip.upcase.presence }
  end

  def counterparty
    raw = attributes["counterparty"]
    return nil unless raw.is_a?(Hash)

    { id: raw["id"].presence&.to_s, name: raw["name"].to_s.strip.presence }
  end

  # Set by Capture::OperationSanitizer when to_amount came from the rate
  # table rather than from the person.
  def to_amount_estimated?
    attributes["to_amount_estimated"] == true && !to_amount.nil?
  end

  def recurring_match_matched?
    attributes.dig("recurring_match", "matched") == true
  end

  def idempotency_key(capture)
    "capture:#{capture.id}:#{index}"
  end

  # Everything that can be checked without the database. `today` is the
  # family's date, which the date bounds are measured from.
  def shape_errors(today: Date.current)
    return [ "operations[#{index}] must be an object" ] unless @object

    errors = type_errors
    return errors if errors.any?
    return [ error("kind", "must be one of #{KINDS.join(', ')}") ] unless KINDS.include?(kind)

    errors.concat(decimal_errors("amount", attributes["amount"], required: true))
    errors.concat(decimal_errors("to_amount", attributes["to_amount"]))
    errors.concat(decimal_errors("rate", attributes["rate"], max_scale: MAX_RATE_SCALE))
    errors << error("currency", "must be a known currency code") unless known_currency?(currency)
    errors.concat(date_errors(today))
    errors << error("account_id", "is required") unless account_id
    errors << error("name", "is too long (maximum is #{MAX_NAME_LENGTH} characters)") if name.to_s.length > MAX_NAME_LENGTH
    errors << error("confidence", "must be a number from 0 to 1") if attributes["confidence"].present? && !confidence&.between?(0, 1)
    errors.concat(fee_errors)
    errors.concat(unsupported_attribute_errors)

    if transfer_kind?
      errors << error("to_account_id", "is required") unless to_account_id
      errors << error("to_account_id", "must differ from account_id") if to_account_id && to_account_id == account_id
    end
    errors << error("rate", "or to_amount is required for an exchange") if kind == "exchange" && !rate && !to_amount
    errors << error("counterparty", "needs an id or a name") if debt_kind? && !(counterparty && (counterparty[:id] || counterparty[:name]))

    errors
  end

  def error(field, message)
    "operations[#{index}].#{field} #{message}"
  end

  # The stored form: known keys only, amounts as decimal strings, the date
  # defaulted to today in the family's timezone, and a server-built summary.
  def normalized(family:, locale:, recurring_match:)
    attrs = attributes.dup
    attrs["date"] = (date || family.local_date).iso8601 if attrs["date"].blank? || date
    attrs["currency"] = currency if currency
    %w[amount to_amount rate].each do |key|
      value = positive_decimal(attrs[key])
      attrs[key] = decimal_string(value) if value
    end
    if (fee_value = fee)
      attrs["fee"] = { "amount" => fee_value[:amount] ? decimal_string(fee_value[:amount]) : attributes.dig("fee", "amount"), "currency" => fee_value[:currency] }
    end
    attrs["tag_ids"] = tag_ids if attrs["tag_ids"].nil? || attrs["tag_ids"].is_a?(Array)
    attrs["counterparty"] = counterparty.transform_keys(&:to_s) if counterparty
    attrs.delete("to_amount_estimated") unless to_amount_estimated?

    normalized_op = self.class.new(attrs, index: index)
    defaults.merge(attrs).merge(
      "index" => index,
      "recurring_match" => recurring_match,
      "summary" => normalized_op.summary(family: family, locale: locale)
    )
  end

  def summary(family:, locale:)
    I18n.with_locale(locale) do
      parts = [ [ I18n.t("captures.kinds.#{kind}", default: kind.humanize.presence || "?"), amount && decimal_display(amount), currency ].compact.join(" ") ]
      parts[0] += " → #{received_label(family)}" if kind == "exchange" && to_amount
      parts << family.categories.find_by(id: category_id)&.name if valid_uuid?(category_id)
      parts << account_label(family, account_id)
      parts << "→ #{account_label(family, to_account_id)}" if transfer_kind? && to_account_id
      parts << counterparty[:name] if debt_kind? && counterparty&.dig(:name)
      parts.compact_blank.join(" · ")
    end
  end

  private
    def type_errors
      errors = SCALAR_ATTRIBUTES.filter_map do |key|
        error(key, "must be a single value") if attributes[key].is_a?(Hash) || attributes[key].is_a?(Array)
      end
      %w[fee counterparty].each do |key|
        errors << error(key, "must be an object") unless attributes[key].nil? || attributes[key].is_a?(Hash)
      end
      tags = attributes["tag_ids"]
      unless tags.nil? || (tags.is_a?(Array) && tags.none? { |tag| tag.is_a?(Hash) || tag.is_a?(Array) })
        errors << error("tag_ids", "must be an array of ids")
      end
      errors
    end

    def unsupported_attribute_errors
      group = debt_kind? ? "debt" : kind
      Array(UNSUPPORTED_ATTRIBUTES[group]).filter_map do |key|
        error(key, "is not supported on #{kind} operations") if attributes[key].present?
      end
    end

    # Positive, and small enough for entries.amount (numeric(19,4)).
    def decimal_errors(field, raw, required: false, max_scale: MAX_AMOUNT_SCALE)
      return required ? [ error(field, "is required") ] : [] if raw.nil? || raw.to_s.strip.empty?

      number = parse_decimal(raw)
      return [ error(field, "must be a decimal number") ] unless number
      return [ error(field, "must be greater than 0") ] unless number.positive?

      integer_digits, fraction_digits = digit_counts(number)
      errors = []
      errors << error(field, "must have at most #{max_scale} decimal places") if fraction_digits > max_scale
      errors << error(field, "must have at most #{MAX_INTEGER_DIGITS} digits before the decimal point") if integer_digits > MAX_INTEGER_DIGITS
      errors
    end

    def date_errors(today)
      return [ error("date", "must be a date (YYYY-MM-DD)") ] unless date

      earliest, latest = today - MAX_PAST, today + MAX_FUTURE
      return [] if date.between?(earliest, latest)

      [ error("date", "must be between #{earliest.iso8601} and #{latest.iso8601}") ]
    end

    def digit_counts(number)
      integer, fraction = number.abs.to_s("F").split(".")
      [ integer.sub(/\A0+(?=\d)/, "").length, fraction.to_s.sub(/0+\z/, "").length ]
    end

    def defaults
      {
        "to_account_id" => nil, "to_amount" => nil, "rate" => nil, "fee" => nil,
        "counterparty" => nil, "category_id" => nil, "merchant_id" => nil, "tag_ids" => [],
        "name" => nil, "notes" => nil, "confidence" => nil, "explanation" => nil
      }
    end

    def fee_errors
      raw = attributes["fee"]
      return [] if raw.blank?

      errors = decimal_errors("fee.amount", raw["amount"], required: true)
      errors << error("fee.currency", "must be a known currency code") unless known_currency?(fee&.dig(:currency))
      errors
    end

    def account_label(family, id)
      return unless valid_uuid?(id)

      family.accounts.find_by(id: id)&.name
    end

    # What arrives on an exchange, e.g. "14.99 USD".
    def received_label(family)
      to_currency = family.accounts.find_by(id: to_account_id)&.currency if valid_uuid?(to_account_id)
      [ decimal_display(to_amount), to_currency ].compact.join(" ")
    end

    def valid_uuid?(value)
      UuidFormat.valid?(value)
    end

    def known_currency?(code)
      return false if code.blank?

      Money::Currency.new(code)
      true
    rescue Money::Currency::UnknownCurrencyError, ArgumentError
      false
    end

    def positive_decimal(value)
      number = parse_decimal(value)
      number if number&.positive?
    end

    def parse_decimal(value)
      return nil if value.nil? || value.is_a?(Hash) || value.is_a?(Array) || value.to_s.strip.empty?

      number = BigDecimal(value.to_s.strip)
      number if number.finite?
    rescue ArgumentError, TypeError
      nil
    end

    # "120.00" for whole and cent amounts, every significant digit otherwise.
    def decimal_string(value)
      integer, fraction = value.to_s("F").split(".")
      fraction = fraction.to_s.sub(/0+\z/, "").ljust(2, "0")
      "#{integer}.#{fraction}"
    end

    def decimal_display(value)
      value.frac.zero? ? value.to_i.to_s : decimal_string(value).sub(/0+\z/, "")
    end
end

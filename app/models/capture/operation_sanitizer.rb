# Checks every field of an operation or question a parser produced (the
# server's LLM or a phone) against the family's own data before Capture sees
# it: ids must belong to the family, amounts and dates must parse, and fields
# a kind can't use are dropped. An operation it can't trust becomes nil.
class Capture::OperationSanitizer
  def initialize(context, input_text: nil)
    @context = context
    @input_text = input_text.to_s
  end

  def operation(raw)
    return unless raw.is_a?(Hash)

    raw = raw.stringify_keys
    kind = raw["kind"].to_s.strip.downcase
    return unless Capture::Operation::KINDS.include?(kind)

    amount = positive_decimal(raw["amount"])
    return unless amount

    account = find_account(raw["account_id"])
    currency = currency_code(raw["currency"]) || account&.currency
    account = account_for_currency(account, currency) unless %w[transfer exchange].include?(kind)
    return unless account

    op = {
      "kind" => kind,
      "amount" => amount,
      "currency" => currency || account.currency,
      "account_id" => account.id,
      "date" => parse_date(raw["date"]),
      "name" => reference(clean_text(raw["name"], 255)),
      "notes" => clean_text(raw["notes"], 1000),
      "confidence" => confidence(raw["confidence"]),
      "explanation" => clean_text(raw["explanation"], 500)
    }
    op["rate"] = positive_decimal(raw["rate"], scale: 12) if raw["rate"].present?
    op["fee"] = fee(raw["fee"]) if raw["fee"].present?

    case kind
    when "expense", "income"
      category = find_category(raw["category_id"])
      op["category_id"] = category&.id
    when "transfer", "exchange"
      to_account = find_account(raw["to_account_id"])
      return if to_account.nil? || to_account.id == account.id

      op["to_account_id"] = to_account.id
      op["to_amount"] = positive_decimal(raw["to_amount"]) if kind == "exchange" && raw["to_amount"].present?
      return if kind == "exchange" && op["rate"].blank? && op["to_amount"].blank?
    else
      counterparty = counterparty_ref(raw["counterparty"])
      return unless counterparty

      op["counterparty"] = counterparty
    end

    unsupported = Capture::Operation::UNSUPPORTED_ATTRIBUTES.fetch(Capture::Operation::DEBT_KINDS.include?(kind) ? "debt" : kind, [])
    op.except(*unsupported).compact
  end

  def question(raw)
    raw = { "text" => raw } if raw.is_a?(String)
    return unless raw.is_a?(Hash)

    text = clean_text(raw.stringify_keys["text"], 300)
    return if text.blank? || text.length < 8 || !text.match?(/[[:alpha:]]{3}/) || !text.include?("?")

    { "text" => text, "options" => Array(raw.stringify_keys["options"]).first(5).filter_map { |o| clean_text(o, 60) } }
  end

  private
    attr_reader :context, :input_text

    def today = context.today

    # Accepts an id, an exact name, or the "<everyday USD account>" form small
    # models copy from the prompt's examples.
    def find_account(value)
      value = reference(value)
      return if value.blank?

      if (everyday = value.match(/\Aeveryday ([A-Za-z]{3,5}) account\z/i))
        return context.everyday_account_for(currency_code(everyday[1]))
      end

      context.accounts.find { |a| a.id == value } || context.accounts.find { |a| a.name.casecmp?(value) }
    end

    # Spending and income in a currency go to the everyday account in that
    # currency, unless the person named a different account themselves.
    def account_for_currency(account, currency)
      return account if account && (account.currency == currency || named_in_input?(account))

      context.everyday_account_for(currency) || account
    end

    def named_in_input?(account)
      input_text.downcase.include?(account.name.downcase.sub(/\s*\(.*\)\z/, ""))
    end

    def find_category(value)
      value = reference(value)
      return if value.blank?

      context.categories.find { |c| c.id == value } || context.categories.find { |c| c.name.casecmp?(value) }
    end

    # An id or name as the model wrote it, without placeholder brackets;
    # "unknown" and "null" mean none.
    def reference(value)
      text = value.to_s.strip.delete_prefix("<").delete_suffix(">").strip
      text unless text.empty? || %w[unknown null none].include?(text.downcase)
    end

    def counterparty_ref(value)
      name = clean_text(value.is_a?(Hash) ? value.stringify_keys["name"] : value, 100)
      return if name.blank?

      known = context.counterparties.find do |c|
        c.name.casecmp?(name) || Array(c.try(:aliases)).any? { |a| a.to_s.casecmp?(name) }
      end
      known ? { "id" => known.id, "name" => known.name } : { "name" => name }
    end

    def fee(value)
      return unless value.is_a?(Hash)

      value = value.stringify_keys
      amount = positive_decimal(value["amount"])
      return unless amount

      { "amount" => amount, "currency" => currency_code(value["currency"]) }.compact
    end

    def positive_decimal(value, scale: 4)
      number = BigDecimal(value.to_s.tr(",", ".").delete(" "))
      return unless number.positive? && number < 10**15

      number.round(scale).to_s("F")
    rescue ArgumentError, TypeError
      nil
    end

    def currency_code(value)
      code = value.to_s.strip.upcase
      return if code.blank?

      Money::Currency.new(code).iso_code
    rescue Money::Currency::UnknownCurrencyError
      nil
    end

    def parse_date(value)
      date = Date.iso8601(value.to_s)
      date.between?(today - 10.years, today + 1.year) ? date.iso8601 : today.iso8601
    rescue ArgumentError, TypeError
      today.iso8601
    end

    def confidence(value)
      Float(value).clamp(0.0, 1.0)
    rescue ArgumentError, TypeError
      0.0
    end

    def clean_text(value, limit)
      text = value.to_s.strip
      text.presence && text.truncate(limit)
    end
end

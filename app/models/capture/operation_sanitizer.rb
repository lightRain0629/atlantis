# Checks every field of an operation or question a parser produced (the
# server's LLM or a phone) against the family's own data before Capture sees
# it: ids must belong to the family, amounts and dates must parse, and fields
# a kind can't use are dropped. An operation it can't trust becomes nil.
#
# Money between two of the person's accounts gets its kind from the accounts'
# currencies: a "transfer" across currencies becomes an "exchange", and an
# "exchange" within one currency a "transfer". An exchange that doesn't say
# how much arrived gets an estimate from the rate table, or a question when
# there is no rate (#operations).
#
# A repayment that doesn't fit what is open with the person (another
# currency, or more than they owe) is kept below auto-save and gets a
# question, so it isn't recorded as a new debt the other way.
class Capture::OperationSanitizer
  # Below Capture::AutoSavePolicy::MIN_CONFIDENCE and Capture::LlmParser::CONFIDENT,
  # so an estimated received amount is never saved unseen.
  ESTIMATED_CONFIDENCE = 0.75

  def initialize(context, input_text: nil, locale: nil)
    @context = context
    @input_text = input_text.to_s
    @locale = locale.presence || I18n.locale
  end

  # Sanitizes a parser's operations and returns them with the questions the
  # checks raised: how much arrived, for an exchange no rate could estimate.
  # Each question's operation_index points into the returned operations.
  def operations(raws)
    sanitized = Array(raws).filter_map { |raw| operation(raw) }.each { |op| repay_in_paid_currency(op) }
    questions = sanitized.each_with_index.filter_map do |op, index|
      received_amount_question(op, index) || repayment_question(op, index)
    end
    [ sanitized, questions ]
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
    # A debt paid in another currency names its rate, and keeps the account the money moved through.
    paid_across_currencies = Capture::Operation::DEBT_KINDS.include?(kind) && raw["rate"].present?
    account = account_for_currency(account, currency) unless %w[transfer exchange].include?(kind) || paid_across_currencies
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
      op["to_amount"] = positive_decimal(raw["to_amount"]) if raw["to_amount"].present?
      kind = op["kind"] = kind_between(op, account, to_account) || kind
      if kind == "transfer"
        op.delete("rate")
      elsif op["rate"].blank? && op["to_amount"].blank?
        return unless op["currency"] == account.currency

        estimate_received_amount(op, to_account)
      end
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
    attr_reader :context, :input_text, :locale

    def today = context.today

    # The kind the accounts' currencies call for, when the amount leaves the
    # source account in its own currency (otherwise confirm reports that).
    def kind_between(op, account, to_account)
      return unless op["currency"] == account.currency

      account.currency == to_account.currency ? "transfer" : "exchange"
    end

    # Fills to_amount from the rate table on the operation's date, rounded to
    # the destination currency, and says so (in the explanation and with
    # to_amount_estimated). Without a rate it stays empty and
    # #received_amount_question asks for it.
    def estimate_received_amount(op, to_account)
      op["confidence"] = [ op["confidence"], ESTIMATED_CONFIDENCE ].min
      rate = table_rate(op["currency"], to_account.currency, Date.iso8601(op["date"]))
      to_amount = rate && (BigDecimal(op["amount"]) * rate).round(precision(to_account.currency))
      return unless to_amount&.positive?

      op["to_amount"] = to_amount.to_s("F")
      op["to_amount_estimated"] = true
      op["explanation"] = translate("estimated_to_amount", from: op["currency"], to: to_account.currency, rate: decimal_display(rate))
    end

    def received_amount_question(op, index)
      return unless op["kind"] == "exchange" && op["rate"].blank? && op["to_amount"].blank?

      to_account = context.accounts.find { |a| a.id == op["to_account_id"] }
      {
        "text" => translate("received_amount_question", account: Capture::Operation.account_with_currency(to_account)),
        "options" => [],
        "operation_index" => index
      }
    end

    # A repayment the model put in another currency at a rate, while nothing
    # is open in that currency, is recorded in the currency the money moved
    # in, so it doesn't open a debt in a currency nobody owed.
    def repay_in_paid_currency(op)
      return unless %w[repay_debt collect_debt].include?(op["kind"]) && op["rate"].present?

      account = context.accounts.find { |a| a.id == op["account_id"] }
      person = context.counterparties.find { |c| c.id == op.dig("counterparty", "id") }
      return if account.nil? || person.nil? || account.currency == op["currency"]

      direction = op["kind"] == "collect_debt" ? "owes_me" : "i_owe"
      return if context.open_debts(person).any? { |debt| debt[:direction] == direction && debt[:currency] == op["currency"] }

      op["amount"] = (BigDecimal(op["amount"]) * BigDecimal(op["rate"])).round(precision(account.currency)).to_s("F")
      op["currency"] = account.currency
      op.delete("rate")
    end

    def repayment_question(op, index)
      return unless %w[repay_debt collect_debt].include?(op["kind"])

      person = context.counterparties.find { |c| c.id == op.dig("counterparty", "id") }
      return unless person

      direction = op["kind"] == "collect_debt" ? "owes_me" : "i_owe"
      open = context.open_debts(person).select { |debt| debt[:direction] == direction }
      return if open.empty?

      same_currency = open.find { |debt| debt[:currency] == op["currency"] }
      return if same_currency && BigDecimal(op["amount"]) <= same_currency[:amount]

      op["confidence"] = [ op["confidence"], ESTIMATED_CONFIDENCE ].min
      debts = open.map { |debt| "#{decimal_display(debt[:amount])} #{debt[:currency]}" }.to_sentence(locale: locale)
      key = same_currency ? "repayment_exceeds_debt_question" : "repayment_currency_question"
      key = "#{key}.#{direction}"
      { "text" => translate(key, person: person.name, debts: debts, amount: "#{decimal_display(BigDecimal(op["amount"]))} #{op["currency"]}"),
        "options" => [], "operation_index" => index }
    end

    def table_rate(from, to, date)
      rate = ExchangeRate.find_or_fetch_rate(from: from, to: to, date: date)&.rate
      rate = BigDecimal(rate.to_s) if rate
      rate if rate&.positive?
    rescue StandardError => e
      Rails.logger.warn("Capture exchange estimate: no #{from}->#{to} rate (#{e.class}: #{e.message})")
      nil
    end

    # Entries store at most 4 decimal places.
    def precision(currency)
      Money::Currency.new(currency).default_precision.to_i.clamp(0, Capture::Operation::MAX_AMOUNT_SCALE)
    end

    def decimal_display(value)
      value.frac.zero? ? value.to_i.to_s : value.to_s("F")
    end

    def translate(key, **options)
      I18n.with_locale(locale) { I18n.t("captures.sanitizer.#{key}", **options) }
    end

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

    # The account's name without "(TMT)", or a word the name starts with that
    # is at least 4 letters and half the name ("redot" for RedotPay), so an
    # everyday word ("check") doesn't name "Checking Account".
    def named_in_input?(account)
      name = account.name.downcase.sub(/\s*\(.*\)\z/, "")
      return true if input_text.downcase.include?(name)

      compact = name.gsub(/[^[:alnum:]]/, "")
      input_text.downcase.scan(/[[:alnum:]]{4,}/).any? { |word| word.length * 2 >= compact.length && compact.start_with?(word) }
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

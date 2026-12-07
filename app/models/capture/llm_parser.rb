# The capture parser that asks the family's LLM (feature :parse_capture) to
# turn a sentence into operations, then validates every field against the
# family's own data before Capture sees it: ids must belong to the family,
# amounts and dates must parse, and fields a kind can't use are dropped.
# Without AI available it behaves like the stub parser (an empty draft).
class Capture::LlmParser
  MAX_QUESTIONS = 3
  MAX_RATES = 20
  MAX_CATEGORIES = 200
  CONFIDENT = 0.8

  def call(capture)
    @capture = capture
    @llm_provider = nil
    return Capture::Parser.new.call(capture) unless llm_provider.available?

    raw = llm_provider.parse_capture(
      text: capture.input_text.to_s,
      context: context,
      conversation: conversation,
      family: family
    )
    raise Capture::Error, "LLM provider failed: #{raw.error&.message}" unless raw.success?

    data = raw.data.is_a?(Hash) ? raw.data.stringify_keys : {}
    operations = Array(data["operations"]).filter_map { |op| sanitize_operation(op) }
    questions = Array(data["questions"]).first(MAX_QUESTIONS).filter_map { |q| sanitize_question(q) }
    # Questions only matter while something is still unclear; small models
    # tend to ask anyway once every operation is already settled.
    questions = [] if operations.any? && operations.all? { |op| op["confidence"].to_f >= CONFIDENT }

    { operations: operations, questions: questions, speech: nil }
  end

  private
    attr_reader :capture

    def family = capture.family

    # The family's own key, or the platform's routes in order (Capture::LlmProviderChain).
    def llm_provider
      @llm_provider ||= Capture::LlmProviderChain.new(family: family, user: capture.user)
    end

    def today = Time.current.in_time_zone(family.timezone.presence || "UTC").to_date

    def context
      {
        today: today.iso8601,
        timezone: family.timezone.presence || "UTC",
        family_currency: family.currency,
        accounts: own_accounts.map { |a| account_row(a) },
        categories: categories.map { |c| { id: c.id, name: c.name } },
        counterparties: counterparties.map { |c| { name: c.name, aliases: Array(c.try(:aliases)) } },
        rates: manual_rates
      }
    end

    # Each earlier question with the answer the person gave.
    def conversation
      by_id = capture.questions.index_by { |q| q["id"] }
      capture.answers.filter_map do |answer|
        question = by_id[answer["question_id"]]
        { question: question ? question["text"] : answer["question_id"], answer: answer["text"] }
      end
    end

    # The person's own accounts; a counterparty's debt accounts are reached
    # through `counterparty`, not picked as an account.
    def own_accounts
      @own_accounts ||= begin
        scope = family.accounts.visible.accessible_by(capture.user)
        scope = scope.where(counterparty_id: nil) if Account.column_names.include?("counterparty_id")
        scope.order(:name).to_a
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

    # Per currency, the account everyday spending comes from: a depository
    # account named like "cash", else the first depository account.
    def everyday_account_ids
      @everyday_account_ids ||= own_accounts.select { |a| a.accountable_type == "Depository" }
                                            .group_by(&:currency)
                                            .values
                                            .map { |accounts| (accounts.find { |a| a.name.match?(/cash|наличн|nagt/i) } || accounts.first).id }
    end

    def categories
      @categories ||= family.categories.order(:name).limit(MAX_CATEGORIES).to_a
    end

    def counterparties
      @counterparties ||= family.respond_to?(:counterparties) ? family.counterparties.order(:name).to_a : []
    end

    def manual_rates
      return [] unless defined?(ManualExchangeRate)

      ManualExchangeRate.order(date: :desc).limit(MAX_RATES).map do |rate|
        { from: rate.from_currency, to: rate.to_currency, rate: rate.rate.to_s, since: rate.date.iso8601 }
      end
    end

    def sanitize_operation(raw)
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

    def sanitize_question(raw)
      raw = { "text" => raw } if raw.is_a?(String)
      return unless raw.is_a?(Hash)

      text = clean_text(raw.stringify_keys["text"], 300)
      return if text.blank? || text.length < 8 || !text.match?(/[[:alpha:]]{3}/) || !text.include?("?")

      { "text" => text, "options" => Array(raw.stringify_keys["options"]).first(5).filter_map { |o| clean_text(o, 60) } }
    end

    # Accepts an id, an exact name, or the "<everyday USD account>" form small
    # models copy from the prompt's examples.
    def find_account(value)
      value = reference(value)
      return if value.blank?

      if (everyday = value.match(/\Aeveryday ([A-Za-z]{3,5}) account\z/i))
        return everyday_account_for(currency_code(everyday[1]))
      end

      own_accounts.find { |a| a.id == value } || own_accounts.find { |a| a.name.casecmp?(value) }
    end

    # Spending and income in a currency go to the everyday account in that
    # currency, unless the person named a different account themselves.
    def account_for_currency(account, currency)
      return account if account && (account.currency == currency || named_in_input?(account))

      everyday_account_for(currency) || account
    end

    def named_in_input?(account)
      capture.input_text.to_s.downcase.include?(account.name.downcase.sub(/\s*\(.*\)\z/, ""))
    end

    def everyday_account_for(currency)
      return if currency.blank?

      own_accounts.find { |a| everyday_account_ids.include?(a.id) && a.currency == currency }
    end

    def find_category(value)
      value = reference(value)
      return if value.blank?

      categories.find { |c| c.id == value } || categories.find { |c| c.name.casecmp?(value) }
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

      known = counterparties.find do |c|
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

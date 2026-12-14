class Provider::Openai::CaptureParser
  include Provider::Openai::Concerns::UsageRecorder

  attr_reader :client, :model, :text, :context, :conversation, :langfuse_trace, :family

  def initialize(client, model: "", text: "", context: {}, conversation: [], langfuse_trace: nil, family: nil)
    @client = client
    @model = model
    @text = text
    @context = context
    @conversation = conversation
    @langfuse_trace = langfuse_trace
    @family = family
  end

  # One chat-completions call with a json_object response format, falling back
  # to no constraint for providers that reject it (as BillSetupSuggester does).
  # Returns the parsed JSON hash; Capture::LlmParser validates every field.
  def parse
    parse_with_format({ type: "json_object" })
  rescue Faraday::BadRequestError => e
    Rails.logger.warn("json_object mode failed for capture parsing, retrying without: #{e.message}")
    parse_with_format(nil)
  end

  private
    def parse_with_format(response_format)
      span = langfuse_trace&.generation(name: "parse_capture_api_call", model: model, input: { model: model, text: text })

      params = {
        model: model,
        messages: [
          { role: "system", content: instructions },
          { role: "user", content: user_message }
        ]
      }
      params[:response_format] = response_format if response_format

      response = client.chat(parameters: params)
      parsed = parse_json_flexibly(response.dig("choices", 0, "message", "content"))

      record_usage(model, response.dig("usage"), operation: "parse_capture", metadata: {
        operation_count: Array(parsed["operations"]).size,
        question_count: Array(parsed["questions"]).size
      })

      span&.end(output: parsed, usage: response.dig("usage"))
      parsed
    rescue => e
      span&.end(output: { error: e.message }, level: "ERROR")
      raise
    end

    def instructions
      <<~INSTRUCTIONS.strip_heredoc
        You turn what a person says about their money into records for their personal finance app.
        The person may write in English, Russian or Turkmen, and may mix them. Reply with JSON only.

        Operation kinds:
        - expense: money left one of their accounts (shopping, food, transport, subscriptions, gifts...)
        - income: money came into one of their accounts (salary, a sale, a refund...)
        - transfer: between two of their own accounts in the same currency
        - exchange: between two of their own accounts in different currencies (rate or to_amount when said)
        - borrow: someone lent them money (they now owe that person)
        - lend: they lent someone money (that person now owes them)
        - repay_debt: they paid back money they owed someone
        - collect_debt: someone paid back money they owed them

        Rules:
        - amount is a positive number; the kind gives the direction.
        - currency is an ISO code. manat / манат / TMT = TMT; dollar / доллар / бакс / $ = USD;
          usdt / tether = USDT; euro / евро / € = EUR. Default to the account's currency.
          Speech recognition often writes manat as "minutes", "minute", "money", "planets" or
          "manners" after an amount ("coffee 25 minutes"); read those as TMT.
        - Ignore words addressed to the assistant ("hey Siri", "log in Atlantis", "can you log").
        - account_id and to_account_id must be ids from ACCOUNTS. For everyday spending and income
          with no account named, use the account marked everyday for that currency. Never pick a
          savings account unless the person names it.
        - category_id must be an id from CATEGORIES that fits, or null.
        - For debt kinds, counterparty is the person's name as said (match KNOWN PEOPLE when it is
          clearly the same person). Use a debt kind only when the words say borrowing, lending or
          paying back.
        - KNOWN PEOPLE may list open_debts: "owes_me" means that person owes them, "i_owe" means
          they owe that person. repay_debt and collect_debt are in the currency of the open debt,
          and amount is at most what is open. When the money moved in another currency (TMT paid
          for a USD debt), amount and currency are the debt's, account_id is the account the money
          went into or came from, and rate = money paid ÷ amount. "Paid off", "погасил(а) долг"
          and "we're even" settle the whole open amount; any money beyond it is a separate
          operation (income or expense), or a question when unclear.
          With nothing open with that person, use the currency the money moved in and no rate.
        - date is YYYY-MM-DD. Use TODAY unless the person says another day ("yesterday", a date).
        - Money moving between two of their accounts whose currencies differ (check ACCOUNTS) is
          exchange, even when they say "transfer" or "sent". Put what arrived in to_amount when they
          say it ("100 usdt to redotpay, 99 usd arrived"); otherwise leave to_amount and rate null.
        - rate: only when the person gives one, as units of the account's currency per unit of the
          operation's currency (e.g. 19.8 for 1 USD = 19.8 TMT on a TMT account).
        - fee: {"amount": number, "currency": code} only when the person mentions a fee.
        - name: a short label for the record ("Groceries", "Salary", "VPN subscription sale").
        - One sentence can hold several operations; list each one.
        - confidence: 0 to 1, how sure you are the operation is exactly right.
        - explanation: one short sentence on how you read it.
        - When you cannot tell something that matters (who a person is, whether it was a debt, a
          repayment or a payment, which account, the amount), do not guess: add a question instead.
          A question has "text" in the person's language and optional short "options".
          Return an empty operations list when nothing can be recorded yet.
        - If ANSWERS are given, they answer earlier questions: use them and do not ask again.

        Examples (ids shortened; use the real ids from ACCOUNTS and CATEGORIES):
        - "coffee 25 manat" → {"operations": [{"kind": "expense", "amount": 25, "currency": "TMT",
          "account_id": "<everyday TMT account>", "category_id": "<Coffee>", "name": "Coffee", "confidence": 0.95}], "questions": []}
        - "borrowed 120 tmt from Batyr" → {"operations": [{"kind": "borrow", "amount": 120, "currency": "TMT",
          "account_id": "<everyday TMT account>", "counterparty": "Batyr", "name": "Borrowed from Batyr", "confidence": 0.9}], "questions": []}
        - "paid back 50 dollars to Batyr" → kind "repay_debt", currency "USD", account_id the everyday USD account, counterparty "Batyr".
        - "Ayshirin paid off her debt with 325 manat" (KNOWN PEOPLE: Ayshirin, open_debts [{"currency": "USD",
          "direction": "owes_me", "amount": "18.0"}]) → kind "collect_debt", amount 18, currency "USD",
          account_id the everyday TMT account, rate 18.0556 (325 ÷ 18), counterparty "Ayshirin".
        - "exchanged 100 usd to manat at 19.8" → {"operations": [{"kind": "exchange", "amount": 100, "currency": "USD",
          "account_id": "<everyday USD account>", "to_account_id": "<everyday TMT account>", "rate": 19.8, "confidence": 0.9}], "questions": []}
        - "sent 100 usdt to A" (A is not one of their accounts and nothing says loan or payment) →
          {"operations": [], "questions": [{"text": "Was the 100 USDT to A a payment, a loan to A, or a transfer to one of your accounts?",
          "options": ["Payment", "Loan to A", "My account"]}]}

        Output exactly this shape:
        {"operations": [{"kind": ..., "amount": ..., "currency": ..., "account_id": ..., "to_account_id": ...,
          "to_amount": ..., "rate": ..., "fee": ..., "counterparty": ..., "category_id": ..., "date": ...,
          "name": ..., "notes": ..., "confidence": ..., "explanation": ...}],
         "questions": [{"text": ..., "options": [...]}]}
      INSTRUCTIONS
    end

    def user_message
      message = +"TODAY: #{context[:today]} (#{context[:timezone]})\n"
      message << "FAMILY CURRENCY: #{context[:family_currency]}\n\n"
      message << "ACCOUNTS:\n#{json_lines(context[:accounts])}\n\n"
      message << "CATEGORIES:\n#{json_lines(context[:categories])}\n\n"
      message << "KNOWN PEOPLE:\n#{json_lines(context[:counterparties])}\n\n" if context[:counterparties].present?
      message << "LATEST MANUAL RATES:\n#{json_lines(context[:rates])}\n\n" if context[:rates].present?
      if conversation.present?
        message << "ANSWERS:\n"
        conversation.each { |turn| message << "- Q: #{turn[:question]}\n  A: #{turn[:answer]}\n" }
        message << "\n"
      end
      message << "WHAT THE PERSON SAID:\n#{text}"
      message
    end

    def json_lines(rows)
      Array(rows).map { |row| "- #{row.to_json}" }.join("\n").presence || "- (none)"
    end

    # LLM output may wrap JSON in markdown fences or thinking tags.
    def parse_json_flexibly(raw)
      raise Provider::Openai::Error, "No message content in response" if raw.blank?

      cleaned = raw.include?("</think>") ? raw.split("</think>", 2).last : raw
      JSON.parse(cleaned)
    rescue JSON::ParserError
      match = cleaned.match(/```(?:json)?\s*(\{[\s\S]*\})\s*```/m) || cleaned.match(/(\{[\s\S]*\})/m)
      raise Provider::Openai::Error, "Could not parse JSON from response: #{raw.truncate(200)}" unless match

      JSON.parse(match[1])
    end
end

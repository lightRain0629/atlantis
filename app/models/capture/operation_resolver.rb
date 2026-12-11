# Validates a capture's operations and loads the records they point at.
# Raises Capture::InvalidError (422) for bad values, ActiveRecord::RecordNotFound
# (404) for IDs outside what the user can see in their family, and
# Capture::AccountNotWritableError (403) for accounts they can see but not write.
class Capture::OperationResolver
  Resolved = Struct.new(:operation, :account, :to_account, :category, :merchant, :tags, keyword_init: true)

  # An account check that failed: the technical `error` for the API's `errors`,
  # and a `detail` (with a message in the person's words) for its `details`.
  Problem = Struct.new(:error, :detail, keyword_init: true)

  def initialize(family:, user:, locale: nil)
    @family = family
    @user = user
    @locale = locale.presence || I18n.locale
  end

  def resolve!(operations)
    today = family.local_date
    raise_invalid!(operations.flat_map { |operation| operation.shape_errors(today: today) })

    resolved = operations.map { |operation| resolve_records(operation) }
    problems = resolved.flat_map { |r| account_problems(r) }
    raise_invalid!(problems.map(&:error), details: problems.map(&:detail))
    resolved
  end

  private
    attr_reader :family, :user, :locale

    # The message is the first problem in the person's words when there is one.
    def raise_invalid!(errors, details: [])
      return if errors.empty?

      message = details.first&.dig(:message) || "Capture operations are invalid"
      raise Capture::InvalidError.new(message, errors: errors, details: details)
    end

    def resolve_records(operation)
      Resolved.new(
        operation: operation,
        account: writable_account!(operation.account_id),
        to_account: operation.to_account_id && writable_account!(operation.to_account_id),
        category: operation.category_id && find!(family.categories, operation.category_id),
        merchant: operation.merchant_id && find!(family.available_merchants_for(user), operation.merchant_id),
        tags: operation.tag_ids.map { |id| find!(family.tags, id) }
      ).tap { find_counterparty!(operation) }
    end

    # Counterparties arrive with A3; until then debt kinds are refused at confirm.
    def find_counterparty!(operation)
      id = operation.counterparty&.dig(:id)
      find!(family.counterparties, id) if id && operation.debt_kind? && family.respond_to?(:counterparties)
    end

    def writable_account!(id)
      account = find!(family.accounts.accessible_by(user), id)
      raise Capture::AccountNotWritableError unless AccountPolicy.new(user, account).permits?(:write)

      account
    end

    def find!(scope, id)
      raise ActiveRecord::RecordNotFound unless UuidFormat.valid?(id)

      scope.find(id)
    end

    def account_problems(resolved)
      operation = resolved.operation
      return [] unless operation.transfer_kind?

      problems = []
      source, destination = resolved.account, resolved.to_account
      if operation.currency != source.currency
        problems << problem(operation, "currency", "currency_not_source", "must be the source account's currency (#{source.currency})",
                            source, destination, currency: operation.currency)
      end
      if operation.kind == "transfer" && source.currency != destination.currency
        problems << problem(operation, "to_account_id", "currency_mismatch", "has a different currency (#{destination.currency}); use kind exchange",
                            source, destination)
      end
      if operation.kind == "exchange" && source.currency == destination.currency
        problems << problem(operation, "to_account_id", "same_currency", "has the same currency (#{destination.currency}); use kind transfer",
                            source, destination, currency: destination.currency)
      end
      problems
    end

    def problem(operation, field, code, error, source, destination, currency: nil)
      message = I18n.with_locale(locale) do
        I18n.t("captures.errors.#{code}",
               account: Capture::Operation.account_with_currency(source), account_currency: source.currency,
               to_account: Capture::Operation.account_with_currency(destination), currency: currency)
      end
      detail = {
        operation_index: operation.index,
        field: field,
        code: code,
        message: message,
        account: account_detail(source),
        to_account: account_detail(destination),
        currency: currency
      }.compact
      Problem.new(error: operation.error(field, error), detail: detail)
    end

    def account_detail(account)
      { id: account.id, name: account.name, currency: account.currency }
    end
end

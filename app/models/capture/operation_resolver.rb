# Validates a capture's operations and loads the records they point at.
# Raises Capture::InvalidError (422) for bad values, ActiveRecord::RecordNotFound
# (404) for IDs outside what the user can see in their family, and
# Capture::AccountNotWritableError (403) for accounts they can see but not write.
class Capture::OperationResolver
  Resolved = Struct.new(:operation, :account, :to_account, :category, :merchant, :tags, keyword_init: true)

  def initialize(family:, user:)
    @family = family
    @user = user
  end

  def resolve!(operations)
    today = family.local_date
    raise_invalid!(operations.flat_map { |operation| operation.shape_errors(today: today) })

    resolved = operations.map { |operation| resolve_records(operation) }
    raise_invalid!(resolved.flat_map { |r| account_errors(r) })
    resolved
  end

  private
    attr_reader :family, :user

    def raise_invalid!(errors)
      raise Capture::InvalidError.new("Capture operations are invalid", errors: errors) if errors.any?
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

    def account_errors(resolved)
      operation = resolved.operation
      return [] unless operation.transfer_kind?

      errors = []
      source, destination = resolved.account, resolved.to_account
      if operation.currency != source.currency
        errors << operation.error("currency", "must be the source account's currency (#{source.currency})")
      end
      if operation.kind == "transfer" && source.currency != destination.currency
        errors << operation.error("to_account_id", "has a different currency (#{destination.currency}); use kind exchange")
      end
      if operation.kind == "exchange" && source.currency == destination.currency
        errors << operation.error("to_account_id", "has the same currency (#{destination.currency}); use kind transfer")
      end
      errors
    end
end

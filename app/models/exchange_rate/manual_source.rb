# Where a stored rate came from. "manual" rows are derived from the rates a
# user entered (ManualExchangeRate); provider imports and lookups never write
# over them.
module ExchangeRate::ManualSource
  extend ActiveSupport::Concern

  included do
    # Prefixed: an unprefixed `provider` scope would replace the
    # ExchangeRate.provider class method that returns the FX provider.
    enum :source, { provider: "provider", manual: "manual" }, prefix: true, default: "provider", validate: true
  end

  class_methods do
    # The ON CONFLICT update for provider rows. Its WHERE leaves a manual row
    # untouched and out of RETURNING. Being part of the statement, it also
    # holds when the manual row is written between reading and upserting.
    def provider_rate_update_sql
      Arel.sql(<<~SQL.squish)
        rate = excluded.rate,
        updated_at = CASE WHEN exchange_rates.rate IS NOT DISTINCT FROM excluded.rate
          THEN exchange_rates.updated_at ELSE CURRENT_TIMESTAMP END
        WHERE exchange_rates.source <> 'manual'
      SQL
    end
  end
end

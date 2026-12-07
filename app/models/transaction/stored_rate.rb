# A transaction's own exchange rate (Transaction#exchange_rate, kept in
# `extra`) as the reports read it.
#
# The stored rate converts the entry's currency into its account's currency:
# `amount × rate` is what the account actually paid or received, and it is
# what Balance::SyncCache books into the account's balance. Reports in another
# currency (normally the family's) follow the same path: an entry already in
# that currency counts as it is; an entry with a stored rate counts as
# `amount × rate` in the account's currency, then converts from the account's
# currency at the rate table; anything else converts from the entry's
# currency at the rate table. So a transaction whose real rate differed from
# the table (a manual rate, say) keeps its own rate in the income statement,
# the cash flow and the transactions summary, as it already does in balances.
#
# A rate counts only when the app would use it, as in
# Transaction#numeric_exchange_rate: the entry's currency differs from the
# account's, and the value is a positive number (or a plain decimal string).
# When the account's currency has no rate into the report currency at all,
# the entry falls back to the table rate from its own currency rather than
# dropping out.
module Transaction::StoredRate
  # Below the size Holding.avg_cost_row_sql allows, so multiplying cannot overflow a query.
  MAX_SQL_RATE = "1e20"
  # No "?" or ":name" in it: callers pass the SQL through sanitize_sql_array,
  # which reads both as binds.
  DECIMAL_STRING_PATTERN = '^[ \t\r\n]*[+]{0,1}([0-9]{1,20}([.][0-9]{0,20}){0,1}|[.][0-9]{1,20})[ \t\r\n]*$'
  DECIMAL_STRING_REGEXP = /\A[ \t\r\n]*\+?([0-9]{1,20}([.][0-9]{0,20})?|[.][0-9]{1,20})[ \t\r\n]*\z/

  class << self
    # The stored rate as a BigDecimal, or nil when the reports wouldn't use
    # one. The same rule as .rate_sql, so the Ruby and SQL reports agree.
    def rate_for(transaction)
      return nil unless transaction.is_a?(Transaction) && transaction.numeric_exchange_rate

      value = transaction.extra["exchange_rate"]
      rate = case value
      when Numeric then value.to_d if value.abs < MAX_SQL_RATE.to_d
      when String then value.to_d if DECIMAL_STRING_REGEXP.match?(value)
      end
      rate if rate&.positive?
    end

    # `amount` (in the entry's currency) in `to`, or nil when no rate converts it.
    # `rate_lookup` is called with (from, to, date) and returns a BigDecimal or nil,
    # so a caller can cache its lookups.
    def convert(entry, amount, to:, rate_lookup:)
      return amount if entry.currency == to

      if (stored = rate_for(entry.entryable))
        return amount * stored if entry.account.currency == to

        account_rate = rate_lookup.call(entry.account.currency, to, entry.date)
        return amount * stored * account_rate if account_rate
      end

      table_rate = rate_lookup.call(entry.currency, to, entry.date)
      table_rate && amount * table_rate
    end

    # SQL for the stored rate, or NULL. Arguments are the SQL aliases of the
    # transactions, entries and accounts tables in the calling query.
    def rate_sql(transaction:, entry:, account:)
      value = "#{transaction}.extra->'exchange_rate'"
      text = "#{transaction}.extra->>'exchange_rate'"
      raw = <<~SQL.squish
        CASE jsonb_typeof(#{value})
          WHEN 'number' THEN CASE WHEN abs((#{text})::numeric) < #{MAX_SQL_RATE} THEN (#{text})::numeric END
          WHEN 'string' THEN CASE WHEN #{text} ~ '#{DECIMAL_STRING_PATTERN}' THEN (#{text})::numeric END
        END
      SQL

      # GREATEST skips NULL, so a missing, zero or negative rate all become NULL.
      "CASE WHEN #{entry}.currency <> #{account}.currency THEN NULLIF(GREATEST(#{raw}, 0), 0) END"
    end

    # SQL for the factor that converts an entry's amount into `to` (a SQL
    # expression, such as a named bind) on the entry's date, by the rule above.
    # NULL when nothing converts it, so the amount drops out of a SUM as with
    # ExchangeRate.rate_sql.
    def conversion_sql(transaction:, entry:, account:, to:)
      stored = rate_sql(transaction: transaction, entry: entry, account: account)
      table_rate = ExchangeRate.rate_sql(from: "#{entry}.currency", to: to, on: "#{entry}.date")
      account_rate = ExchangeRate.rate_sql(from: "#{account}.currency", to: to, on: "#{entry}.date")

      <<~SQL.squish
        CASE
          WHEN #{entry}.currency = #{to} THEN 1
          WHEN (#{stored}) IS NOT NULL THEN COALESCE((#{stored}) * (#{account_rate}), #{table_rate})
          ELSE #{table_rate}
        END
      SQL
    end
  end
end

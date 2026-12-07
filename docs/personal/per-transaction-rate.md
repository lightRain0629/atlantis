# Per-transaction exchange rate (personal fork)

A transaction in another currency than its account can keep the rate it was actually converted at, for example a $10 purchase paid from a TMT cash account at 20 when the instance-wide manual rate is 19.8. Balances and reports then count it at 20; everything else keeps using the rate table.

Status: task A2 (option B of `ai-routing.md`). If a change is needed, update this file in the same PR.

## What the rate means
`Transaction#exchange_rate`, stored in `transactions.extra["exchange_rate"]`, is **how many units of the account's currency one unit of the entry's currency cost**: `entry.amount × rate` is the amount in the account's currency. For the purchase above the entry is `10 USD` on a TMT account with rate `20`, so the account pays `200 TMT`.

- It only applies when the entry's currency differs from its account's. On an entry in the account's own currency it is ignored (`Transaction#numeric_exchange_rate` returns nil).
- It must be a positive number. The form and API setter store it as a JSON number; a value written straight into `extra` also counts if it is a plain decimal string (`"20"`, `" 20.5 "`). Anything else (zero, negative, `"1e3"`, junk) is treated as no rate.

Who writes it:
- **The new-transaction form** ("Convert" / "Calculate rate" tabs) and **the transaction drawer**, which shows and edits it for an entry in another currency than its account (not for transfer legs). Clearing it goes back to the rate table. Changing it syncs the account. The field appears or goes away as soon as the entry's currency is changed in the drawer.
- **Captures.** `Capture::Recorder` writes the operation's `rate` as `exchange_rate` when the operation's currency differs from the account's, and for a fee in the operation's currency. `capture-api.md` defines `rate` as units of the account's currency per one unit of the operation currency, which is the same direction. `Transaction::StoredRateTest` confirms a captured `10 USD` at rate `20` on a TMT account counts as `200 TMT`.
- **Providers** that report the rate they used (for example Wise). A rate the user edited is kept on re-import (see `Account::ProviderImportAdapter`).

Transfers don't use this field. `Transfer::Creator` applies its `exchange_rate` (`custom_rate`) when it builds the legs, so each leg is stored in its own account's currency and reports need no rate for them.

## How reports read it
One rule, in `Transaction::StoredRate` (SQL `conversion_sql`, Ruby `convert`), to convert an entry into the report currency (the family's):

1. An entry already in the report currency counts as it is. Its rate doesn't matter: a `200 TMT` purchase on a USD card is `200 TMT` in a TMT family.
2. An entry with a stored rate counts as `amount × rate` in its account's currency, then converts from the account's currency at the rate table (1 when that is the report currency).
3. Anything else converts from the entry's currency at the rate table, as before (`ExchangeRate.rate_sql`).

If step 2 finds no rate from the account's currency into the report currency at all, the entry falls back to step 3 rather than dropping out.

Where it is used:

| Figure | Where | How |
|---|---|---|
| Account balances | `Balance::SyncCache` | Already used the stored rate (upstream); unchanged |
| Net worth, balance sheet | `BalanceSheet` | Sums account balances, which already include the rate |
| Income statement, budgets, dashboard, cash flow, family and category stats | `IncomeStatement::ScopedTransactionsQuery#converted_amount_sql` | `Transaction::StoredRate.conversion_sql` |
| Transactions page summary | `Transaction::Search#totals` | `Transaction::StoredRate.conversion_sql` |
| Reports page breakdowns, top expenses | `ReportsController#report_amount_converter` | `Transaction::StoredRate.convert` |
| Goals | `Goal` | Already passed the stored rate (upstream); unchanged |

`ExchangeRate::CONVERSION_CACHE_VERSION` was bumped (`fx2-a2`) so cached totals computed under the old rule aren't served after deploy. A later rate edit touches the entry, which moves the usual cache keys.

**Performance.** For rows without a stored rate the only extra work is reading `extra->'exchange_rate'`. The table-rate subqueries are the existing indexed lookups on `exchange_rates`, and the one from the account's currency runs only for rows that have a stored rate and whose account isn't in the report currency.

## Limits and notes
- Only the conversion into the account's currency is per transaction. The step from the account's currency into the family currency (when they differ) uses the rate table, the same rate that converts the account's balance in net worth.
- A rate on an entry in the account's own currency does nothing; to record that a TMT purchase cost a particular amount of dollars, put the entry in the account where the dollars were.
- Rates of 1e20 or more are ignored by reports (the same bound as trade rates in `Holding`). The balance sync has no such bound.
- Some figures still read only the rate table: the investment flow and investment totals (dividends, interest and other cash income in investment accounts) and property purchase costs. A transaction there with its own rate counts at the table rate in those figures, though its account's balance uses its own rate.
- `Balance::SyncCache` hands the raw value to `Money#exchange_to`, which reads it with `.to_d`. A string written straight into `extra` that isn't a plain decimal (`"1e3"`, `"20abc"`) is ignored by reports but still counts in balances (as 1000 and 20). The form, the drawer, the API and captures always store a number, so only a direct write can cause this.
- Splitting an entry copies its rate onto every part, so the parts still add up to the parent's amount in reports.
- Rates per transaction don't change the instance-wide rate table; manual rates (`manual-exchange-rates.md`) are still the fallback for every entry without one.

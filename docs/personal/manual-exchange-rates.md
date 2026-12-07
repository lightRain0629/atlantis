# Manual exchange rates (personal fork)

Lets you enter your own rate for a currency pair, such as the TMT market rate (USD→TMT 19.8 from 2026-12-01), when the provider only has the official one. A manual rate replaces the provider's rate and is never overwritten by a sync.

Status: task A1. If a change is needed, update this file in the same PR.

## What you enter
A manual rate (`ManualExchangeRate`, table `manual_exchange_rates`) has a pair, a date and a rate: `from_currency`, `to_currency`, `date` and `rate` (how many units of `to_currency` one unit of `from_currency` buys).

- **It holds until the next manual rate.** It applies from its date until the day before the next manual rate of the same pair, however far apart the two are. There is no lookback limit.
- **Both directions.** USD→TMT 19.8 also gives TMT→USD 1/19.8, stored to 12 decimal places like provider inverses. Each pair can have one manual rate per day, in either direction. Entering TMT→USD later is the next rate of the same pair.
- **Manual from the first date on.** From a pair's first manual date on, the pair uses only manual rates, and provider rates stop the day before. Before that date the provider's history stays as it is.
- **Instance-wide.** Exchange rates are shared by every family on the installation, so manual rates are too. Only users who manage the instance's settings (`User#manages_instance_settings?`, as for Settings → Self-hosting) can change them, on a self-hosted instance, in the UI or the API.
- Dates from 2000-01-01 up to one year ahead are accepted. A future rate takes over on its date.

## How it fits the rate readers
The app reads rates from `exchange_rates` in many places. Some look for the exact day (trade cost basis, transfer matching), some look back 5 days (`NEAREST_RATE_LOOKBACK_DAYS`: `find_or_fetch_rate`, `rates_for`, balance materialization) and some take the latest rate on or before the day (`rate_sql`: reports, net worth). So a manual rate isn't stored as a single row. `ManualExchangeRate::Pair` writes **one `exchange_rates` row per day, in both directions, marked `source = 'manual'`**, from the pair's first manual date through today (or through the last manual date, if that is later). Every reader then finds the manual rate, and none of them had to change. The provider importer already stores one row per day the same way (gap-filled, last value carried forward).

Days after today are added as they come:
- `ExchangeRate.import_provider_rates` (each account sync, the daily market data import, "refresh market data") first carries the pair's latest manual rate forward to today, then imports provider rates only up to the day before the pair's first manual date. If nothing is left to import, it doesn't call the provider at all.
- `ExchangeRate.find_or_fetch_rate` does the same before it would ask the provider: for a day governed by a manual rate it returns that rate and never calls the provider.

**Bounded writes.** Saving a manual rate rewrites only the days it changes: from the earliest changed date to the day before the pair's next manual rate (or the end). Up to 400 days (`ManualExchangeRate::Pair::INLINE_DAYS`) are written in the save. A longer span, such as a first rate entered years back, is written by `ManualExchangeRateMaterializeJob`, which then queues the account refresh. Carry-forward does the same for a gap of more than 400 days, queued once per span. Until the job has run, `ManualExchangeRate.stored_rate` (and so `find_or_fetch_rate` and `rates_for`) answers from the governing manual rate itself, Other readers see those days as they were: at their previous manual rate, or missing. A reader that falls back to the latest stored rate at any distance may then use the provider rate from before the first manual date. This lasts until the job runs, normally seconds.

## What protects manual rows
- `exchange_rates.source`: `provider` (the default) or `manual`.
- `ExchangeRate::Importer#upsert_rows` upserts with `ON CONFLICT … DO UPDATE … WHERE exchange_rates.source <> 'manual'` (`ExchangeRate.provider_rate_update_sql`). A manual row is left as it is, even when a caller bypasses the date limit (including `clear_cache: true` refreshes) or the manual row is written while an import runs. The guard is part of the statement, so there's no read to race.
- `MarketDataResetJob` deletes only `provider` rows.
- Saves of a pair take a Postgres advisory lock on the pair (`ManualExchangeRate::Pair.lock!`, also taken by the job and by carry-forward writes), then check again that the day is free. So USD→TMT and TMT→USD saved at the same moment for the same day can't both be stored.
- Creating, editing or deleting a manual rate rewrites the pair's manual rows. It removes provider rows from the first manual date on, so they can't shadow manual ones. Then a job (`ManualExchangeRateRefreshJob`) syncs the affected accounts from the first changed day: accounts in one currency of the pair with entries or holdings in the other, or whose family currency is the other. The sync rebuilds balances converted at the old rate and imports provider rates again for days no manual rate covers any more.
- Deleting manual rows moves the figure-cache keys (`ExchangeRate.updated_at_version`), so cached totals don't keep the removed rate.

## UI
Settings → Advanced → **Exchange rates** (`/settings/exchange_rates`, self-hosted, shown only to users who manage the instance's settings). It lists manual rates by pair, with the day each one ends and the inverse rate, and lets you add, edit and delete them in a dialog.

## API
`/api/v1/exchange_rates`, documented in `docs/api/openapi.yaml`. `GET` needs the `read` scope. `POST`, `PATCH` and `DELETE` need `read_write`, a user who manages the instance's settings and a self-hosted instance.

```json
{
  "id": "uuid",
  "from_currency": "USD",
  "to_currency": "TMT",
  "date": "2026-12-01",
  "rate": "19.8",
  "inverse_rate": "0.050505050505",
  "effective_until": null,
  "source": "manual",
  "created_at": "2026-12-06T10:00:00Z",
  "updated_at": "2026-12-06T10:00:00Z"
}
```
- `GET /api/v1/exchange_rates?currency=TMT&start_date=…&end_date=…&page=…&per_page=…` returns `{ "exchange_rates": [...], "pagination": {...} }`, ordered by date.
- `POST /api/v1/exchange_rates` with `{ "exchange_rate": { "from_currency", "to_currency", "date", "rate" } }` returns `201`.
- `PATCH /api/v1/exchange_rates/:id` takes the same fields, any subset. `DELETE` returns `204`.
- `effective_until` is the day before the next manual rate of the pair, or `null` while it's the latest.
- Errors: `422 validation_failed` (bad date or rate, a date before 2000-01-01 or more than a year ahead, same currency on both sides, a manual rate already on that day for the pair), `403` (scope, a user who doesn't manage the instance's settings, guest or managed instance) and `404`.

## Limits and notes
- Only the pair itself and its inverse change. A pair that the provider derives through USD (`ExchangeRate::UsdCross`, e.g. TMT→EUR from TMT→USD × USD→EUR) still uses the provider's legs. For a family in another currency, add a manual rate for that pair too.
- Rates per transaction take precedence over manual rates for the entries they're set on: `Transaction#exchange_rate` (in `extra`) in balances and in every report (income statement, cash flow, transactions summary, Reports page), and `Transfer::Creator`'s `custom_rate` when the transfer's legs are built. See `per-transaction-rate.md` (task A2).
- **USDT** is meant to come from the provider, not be entered by hand. Twelve Data quotes `USDT/USD` as a symbol. Frankfurter has no crypto. Yahoo Finance is asked for `USDTUSD=X`, but Yahoo lists the coin as `USDT-USD`, so with Yahoo or Frankfurter USDT gets no rate and its amounts are left out of totals (the page says the rate is missing). This wasn't verified live, because the session had no network access. Supporting USDT on Yahoo would mean a crypto-symbol fallback in `Provider::YahooFinance`, which is a separate change.

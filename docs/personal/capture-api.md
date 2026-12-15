# Capture API (personal fork)

Turns what the user says, types or photographs ("borrowed 120 TMT from Batyr", a receipt photo) into finance records. Each capture is parsed into **operations**. Depending on the auto-save policy, it is either saved straight away or returned as a **draft** for the user to confirm.

Clients: the Flutter app (capture screen), the iOS App Intent / Siri AI action, an iOS Shortcut, and the Android share target. All of them use only this API.

Status: **contract v1**. Tasks that implement it: A4a (model, endpoints, confirm), A4b (LLM parser), A3 (debt kinds), A4c (files), P2 (operations parsed on the phone, the parse context endpoint). If a change is needed, update this file in the same PR and say so in the PR description.

## Conventions
- Base path `/api/v1/captures`. Auth works as in the rest of `/api/v1` (`app/controllers/api/v1/base_controller.rb`): `X-Api-Key` or an OAuth bearer token. `GET` needs the `read` scope; everything else needs `read_write`.
- Errors use the existing shape `{ "error": "<code>", "message": "...", "errors": ["..."] }`. A `422 validation_failed` about a problem the server knows by code also has `details` (see [Validation errors](#validation-errors)).
- Every authenticated capture response carries the family's daily AI allowance (see [Daily AI quota](#daily-ai-quota)): `X-Ai-Quota-Remaining` (tokens left today, an integer) and `X-Ai-Quota-Reset` (when it starts over, ISO 8601 UTC). That includes errors (`403`, `404`, `409`, `422`, `502`, the API-wide `429` rate limit) and `304` from `GET /captures/context`; only a `401` (no identity, so no family) goes without. Both are left out when the family isn't limited.
- Amounts are **positive decimal strings** (`"120.00"`). The operation `kind` says which direction money moves. Currencies are ISO codes from `config/currencies.yml` (`TMT`, `USD`, `USDT`, `EUR`…).
- Dates are `YYYY-MM-DD` in the family's timezone (`families.timezone`). If the user doesn't say a date, it's today in that timezone.
- Everything is scoped to `Current.family`. Account, category, merchant, tag and counterparty IDs from another family are rejected (`404 not_found`, never revealing that the ID exists). An account in the family that the user can't see is a 404 too. One they can see but not write (a read-only share) is `403 forbidden`, as in the rest of `/api/v1`.

## Resources

### Capture
```json
{
  "id": "uuid",
  "status": "draft",
  "source": "app",
  "parser": "server:llm",
  "input": { "text": "coffee 25 manat", "files": [{ "id": "uuid", "filename": "receipt.jpg", "content_type": "image/jpeg" }] },
  "operations": [Operation],
  "questions": [Question],
  "speech": "Expense 25 TMT · Coffee · Cash (TMT). Save?",
  "error": null,
  "auto_saved": false,
  "entry_ids": [],
  "created_at": "2026-12-03T10:15:00Z",
  "confirmed_at": null
}
```
- `status`: `parsing` (create is still running the parser) · `failed` (the parser failed; see `error`) · `draft` (waiting for confirm) · `needs_input` (has `questions`; it can't be confirmed until they're answered) · `auto_saved` (records created without confirmation) · `confirmed` · `discarded`.
- `error`: `null`, or `{ "code": "...", "message": "..." }` when `status` is `failed`. The message is safe to show; the underlying cause goes to the debug log, not the client. Codes:
  - `parse_failed`: the parser failed (the platform's AI is down, or answered with something unusable). A retry may succeed.
  - `family_ai_key_failed`: the family's own AI key (see "Provider choice" below) failed: refused, out of credit, rate limited, the model missing, or its provider down or too slow. The message names the reason and asks the user to fix the key or remove it in Settings. It doesn't fall back to the platform key. A rate limit or an outage can pass, so a later retry may work; a refused key or no credit needs the key fixed or removed first. An unusable answer on the key is `parse_failed`, as on the platform.
  - `quota_exceeded`: the family spent today's free AI allowance on the platform key, so the server didn't parse. The error also has `resets_at` (for example `"2026-12-08T19:00:00Z"`): the next midnight in the family's timezone, in UTC. A retry after it parses the capture again. A family whose own AI key serves capture parsing parses with that key and never gets this code.
- `source`: `app` | `siri` | `shortcut` | `share` | `api`, or `assistant` for captures made by the chat and MCP tools (`docs/personal/assistant-capture.md`; the API doesn't accept it). Used for analytics and auto-save policy.
- `parser`: where the operations came from. `server:llm` (the LLM parser), `server:stub` (AI unavailable: an empty draft), or the phone's `device:rules` | `device:apple_fm` | `device:local_model`. Set by create and by every re-parse (a retry, or `answer`, which parses on the server); PATCH and confirm don't change it. `null` on captures from before it was recorded.
- `speech`: one short sentence in the user's locale, for Siri or a TTS to read aloud. It covers all operations.
- `entry_ids`: the entries created by confirm or auto-save. Undo removes these.

### Operation
```json
{
  "index": 0,
  "kind": "expense",
  "amount": "25.00",
  "currency": "TMT",
  "account_id": "uuid",
  "to_account_id": null,
  "to_amount": null,
  "rate": null,
  "fee": null,
  "counterparty": null,
  "category_id": "uuid",
  "merchant_id": null,
  "tag_ids": [],
  "date": "2026-12-03",
  "name": "Coffee",
  "notes": null,
  "confidence": 0.93,
  "recurring_match": { "matched": true, "similar_count": 41, "pattern": "Coffee · Cash (TMT) · 15–30 TMT" },
  "summary": "Expense 25 TMT · Coffee · Cash (TMT)",
  "explanation": "\"coffee\" matches your Coffee category; manat = TMT; daily cash spending comes from Cash (TMT)."
}
```

| kind | Meaning | Required fields | Saved as |
|---|---|---|---|
| `expense` | Money out of my account | `account_id`, `amount`, `currency` | Entry + Transaction (outflow) |
| `income` | Money into my account | `account_id`, `amount`, `currency` | Entry + Transaction (inflow) |
| `transfer` | Between two of my accounts, same currency | `account_id` (from), `to_account_id` | `Transfer::Creator` (+ `fee`) |
| `exchange` | Between two of my accounts, different currencies | `account_id`, `to_account_id`, and `rate` or `to_amount` | `Transfer::Creator` with `exchange_rate:` (+ `fee`) |
| `borrow` | A person lends me money (I owe more) | `account_id` (where it arrived), `counterparty` | `Counterparty::DebtRecorder`: transfer from the person's Loan account |
| `lend` | I lend a person money (they owe more) | `account_id` (where it left), `counterparty` | `Counterparty::DebtRecorder`: transfer to the person's OtherAsset account |
| `repay_debt` | I pay back what I owe | `account_id`, `counterparty` | `Counterparty::DebtRecorder`: transfer to the person's Loan account |
| `collect_debt` | A person pays me back | `account_id`, `counterparty` | `Counterparty::DebtRecorder`: transfer from the person's OtherAsset account |

- `amount`, `to_amount` and `fee.amount` must be greater than 0, with at most 4 decimal places and 15 digits before the point (entries store `numeric(19,4)`). `rate` allows 12 decimal places. `date` must lie between 10 years before and 1 year after today in the family's timezone. Anything else is `422 validation_failed`.
- Values of the wrong type are `422`, never dropped: an operation that isn't an object, a scalar `fee` / `counterparty`, a `tag_ids` that isn't an array, an object or array where a single value belongs.
- `rate` is optional on every kind: units of the account's (for `exchange`, the destination's) currency per one unit of the operation currency. When the operation currency differs from the account currency, it becomes the transaction's stored rate (`Transaction#exchange_rate`). On `exchange` it's the transfer's custom rate; when `to_amount` is given too, `to_amount / amount` wins. If it's missing, the rate table is used (manual rates first, see A1).
- On `transfer` and `exchange`, `currency` must be the source account's currency, because the amount leaves that account.
- **Kind from the accounts' currencies.** Operations from a parser (the LLM, or the phone's `operations` on create) whose `currency` is the source account's get their kind from the two accounts: a `transfer` between accounts in different currencies becomes an `exchange`, and an `exchange` within one currency becomes a `transfer` (its `rate` and `to_amount` dropped). An exchange with neither `rate` nor `to_amount` gets `to_amount` from the rate table (`ExchangeRate.find_or_fetch_rate`, manual rates included) for the operation's date, rounded to the destination currency's precision; its `explanation` says so ("Received amount estimated at 1 USDT = 0.99912 USD. If a different amount arrived, change it or say how much.", in the capture's locale), `to_amount_estimated` is `true`, and its `confidence` is capped at 0.75, below the auto-save threshold. `to_amount_estimated` is only kept on an exchange with a `to_amount`; the phone doesn't send it back, so a PATCH or confirm with its own operations clears it, and a client that changes `to_amount` should drop it. Without a rate it stays an exchange without an amount, and a question asks how much arrived ("How much arrived in RedotPay (USD)?", with `operation_index`), so the capture is `needs_input`; the answer is parsed on the server like any other. A `collect_debt` or `repay_debt` with a known person is checked against their `open_debts` in that direction: when something is open but not in the operation's currency, or the amount is more than what is open, its `confidence` is capped at 0.75 and a question asks how much of the debt it covered ("Ayshirin owes you 18 USD. How much of that did the 325 TMT pay off?") or whether part of it was for something else. Nothing open in that direction raises no question (a debt from before Atlantis). A debt operation with a `rate` keeps its `account_id` even when the account holds another currency, so "paid 18 USD of debt with 325 TMT" stays on the TMT account. When nothing is open with the person in the operation's currency (in that direction) and it has a `rate` into another account currency, it is recorded in the account's currency instead (`amount × rate`, rate dropped), so it doesn't open a debt in a currency nobody owed. Operations sent with PATCH or confirm aren't changed: they're the person's edit, and a mismatch there is a `422` with `details`.
- The summary of an exchange with `to_amount` shows what arrives: "Exchange 15 USDT → 14.99 USD · Trust Wallet · → RedotPay".
- `fee`: `{ "amount": "1.00", "currency": "USD" }`. It's charged to the source account. On `expense` and `income` it's a separate entry in the Fees category; a fee in the operation's currency gets the operation's `rate`, as the main entry does. On `transfer` and `exchange` it's `Transfer::Creator`'s source fee, converted to the source account's currency (with the operation's rate when the fee is in the destination currency, otherwise the rate table).
- `counterparty`: `{ "id": "uuid" | null, "name": "Batyr" }`. With an `id`, it must be one of the family's counterparties (otherwise `404 not_found`, from PATCH too). With `id: null`, confirm matches the name or an alias, or creates the counterparty. Debt kinds are saved by `Counterparty::DebtRecorder`, with the operation's `amount`/`currency`/`rate` and `idempotency_key = "capture:<capture_id>:<index>"`; see `docs/personal/people.md` and "Debt kinds" below. A debt in another currency than `account_id`'s uses `rate` as the price of one unit of the debt currency in the account's currency. If the key was already used for a different request, the recorder raises `Counterparty::DebtRecorder::IdempotencyMismatch`, which confirm returns as 422.
- Fields a kind can't use are refused (`422`, "… is not supported on … operations") rather than silently ignored:

  | kind | refused | applied |
  |---|---|---|
  | `transfer` | `category_id`, `merchant_id`, `to_amount` | `name` (both legs), `notes` (the transfer), `tag_ids`, `fee` |
  | `exchange` | `category_id`, `merchant_id` | as `transfer`, plus `to_amount` / `rate` |
  | debt kinds | `to_account_id`, `to_amount`, `category_id`, `merchant_id`, `tag_ids`, `fee` | `name` (both legs), `notes`, `rate` |

  `name` replaces the generated "Transfer to …" names when given; without it they stay.
- `confidence` (0–1) is written by the parser. `recurring_match` and `summary` are computed by the server each time the operations change (parse, answer, PATCH), so a value the parser or a client sends is replaced. Clients show them; the server uses them for auto-save.

### Question
```json
{ "id": "q1", "text": "Is Arslan a person you lent money to, or did you pay him for something?", "options": ["Lent to him", "Paid for something", "He repaid me"], "operation_index": 0 }
```

## Endpoints

### `POST /api/v1/captures`
JSON, or multipart when there are files.

| Param | Type | Notes |
|---|---|---|
| `text` | string | At least one of `text` / `files` is required |
| `files[]` | file | Up to 10 files, 20 MB each. jpeg, png, heic, webp, pdf (A4c; before that → `415 unsupported_file_type`) |
| `source` | string | Default `api` |
| `mode` | `auto` \| `draft` | `auto` (the default) allows auto-save; `draft` never auto-saves |
| `locale` | string | Language for `speech` / `questions`. Defaults to the user's locale |
| `client_ref` | string | Idempotency for the request itself. The same `client_ref` from the same user is a retry of that request (see below) |
| `operations` | [Operation] | Operations the phone already parsed (at most 20). Requires `parser` |
| `parser` | string | `device:rules` \| `device:apple_fm` \| `device:local_model`. Only with `operations` |

Response `201` with a Capture whose status is `draft`, `needs_input`, `auto_saved` or `failed`.

**Operations parsed on the phone.** With `operations`, the server skips its own parse. Each operation goes through the same checks as the LLM parser's output (`Capture::OperationSanitizer`): ids and names must resolve to the user's own accounts, the family's categories and people; amounts, currencies and dates must parse; spending (and a debt without a `rate`) in a currency its account doesn't hold moves to the everyday account in that currency, unless the text names the account (its name without "(TMT)", or a word the name starts with that is at least 4 letters and half the name: "redot" for RedotPay, but not "check" for Checking Account); a transfer across currencies becomes an exchange (see "Kind from the accounts' currencies" above); fields a kind can't use are dropped; `confidence` is clamped to 0–1. An operation that fails these checks is dropped rather than refused, so an id from another family never reaches the capture. The rest then follows the normal flow: validation, the auto-save policy (the same thresholds as for the LLM's operations) and the draft. If some operations were dropped, the capture is never auto-saved: it comes back as a `draft` with what survived, so the person sees that something is missing. If no operation survives, the text is parsed on the server instead, and `parser` says so.

The phone asserts its own `confidence` for each operation, and the server trusts that value for the auto-save policy's confidence gate; it doesn't re-score device-parsed operations. The other gates still apply (mode `auto`, the user's auto-save setting, no questions, expense or income only, a recurring match computed on the server, the amount limits), so an over-confident phone can at most skip the confirmation of a small, familiar transaction. `operations` that isn't an array, more than 20 of them, a missing or unknown `parser`, or `parser` without `operations` → `422 validation_failed`. A retry with the same `client_ref` that re-parses a `failed` capture uses the operations sent with the retry.

A retry with the same `client_ref` (Siri timing out and asking again, say) always gets the same capture id:
- while the first request is still parsing → `409 capture_in_progress` with `Retry-After: 2` (seconds). A capture still `parsing` after 2 minutes counts as abandoned and is parsed again.
- if the first parse `failed` → the capture is parsed again and returned (200), so a transient parser error heals on retry.
- otherwise → the existing capture (200).

A `failed` capture created without a `client_ref` is parsed again with `POST /captures/:id/answer` and `{ "answers": [] }` (or discarded with DELETE). An unexpected server error while parsing also leaves the capture `failed`, not `parsing`, and the request gets a 500.

### `GET /api/v1/captures/context`
What the phone's own parser needs, in one response for its cache (`read` scope):

```json
{
  "version": "9f2c…(sha256)",
  "today": "2026-12-07",
  "timezone": "Asia/Ashgabat",
  "family_currency": "TMT",
  "accounts": [{ "id": "uuid", "name": "Cash (TMT)", "type": "Depository", "currency": "TMT", "everyday": true }],
  "categories": [{ "id": "uuid", "name": "Coffee" }],
  "counterparties": [{ "name": "Batyr", "aliases": ["Батыр"], "open_debts": [{ "currency": "USD", "direction": "owes_me", "amount": "18.0" }] }],
  "rates": [{ "from": "USD", "to": "TMT", "rate": "19.5", "since": "2026-12-01" }],
  "history": [{ "name": "Coffee", "category_id": "uuid", "account_id": "uuid", "count": 41, "last_used": "2026-12-06", "kind": "expense", "amount": "25.0", "currency": "TMT" }]
}
```
- Everything except `version` and `history` is exactly the context the LLM parser gets (`Capture::ParseContext`): the visible accounts the user can record into (owned, or shared with full control; not read-only shares, which confirm would refuse, and not people's debt accounts), with the everyday account per currency marked; up to 200 categories; the family's people; the latest 20 manual rates.
- `open_debts` (only on people with something open): per currency, what is still owed, from the synced balances of the debt accounts the user can see (as on the People list). `direction` is `owes_me` when the person owes the family and `i_owe` when the family owes them; `amount` is positive. Settled currencies are left out.
- `history`: names of the user's ordinary transactions (not transfers) in those accounts from the last 90 days, most frequent first, at most 200. A name appears once (ignoring case), with the category and account it most often went to; `count` is how often that combination was used. `kind` (`expense` or `income`), `amount` (positive) and `currency` are those of its latest entry, for one-tap presets such as the iOS widget.
- `version` changes whenever any of the content does (`today` included, so at least daily), and only then: every list has a fixed order, with ties broken by id (history prefers the categorized row of a tie), so two requests over the same data get the same `version`.
- For caching, use the `ETag` response header, not `version`: the server derives a weak ETag from the version (`W/"…"`), so the raw version never matches. Send the `ETag` header back unchanged in `If-None-Match`, and an unchanged context is `304 Not Modified` with no body.

### `GET /api/v1/captures` · `GET /api/v1/captures/:id`
The list is the user's captures, newest first, paginated like the other index endpoints. Filter with `status=`. The app's "recent / undo" list uses it.

### `PATCH /api/v1/captures/:id`
`{ "operations": [Operation] }` replaces the whole operations list after the user edits it. Allowed only in `draft` / `needs_input` (otherwise `409 capture_not_editable`). The same validation as confirm applies, without saving anything. The questions stay: a `needs_input` capture still needs `answer`.

### `POST /api/v1/captures/:id/answer`
`{ "answers": [{ "question_id": "q1", "text": "Lent to him" }] }` re-parses with the answers added to the context and returns the updated Capture (it may now auto-save). Siri uses this for its follow-up question. Each `question_id` must be one of the capture's current questions (otherwise `422`); answers accumulate across calls. If the parser fails → `502 parse_failed` (`502 family_ai_key_failed` when the family's own key failed), and the capture is left exactly as it was (answers not saved). Over the daily AI quota the answer returns `200` with the capture `failed` (`quota_exceeded`): its answers are saved and its `questions` and `operations` are cleared, as on any failed capture, so `{ "answers": [] }` after `resets_at` parses it again with the answers. A `parsing` capture → `409 capture_in_progress` (also for PATCH, confirm and DELETE).

On a `failed` capture, `{ "answers": [] }` parses the input again, as a create retry with the same `client_ref` would, and returns the capture with 200 (`draft`, `needs_input`, `auto_saved`, or `failed` again with `error`). Any other answers on a `failed` capture → `409 capture_not_editable`; an empty list on any other capture → `422`.

### `POST /api/v1/captures/:id/confirm`
Optional `{ "operations": [...] }` (works like PATCH, then confirms). It creates every record **in one database transaction**, and if one operation fails, nothing is saved. Each created entry gets `idempotency_key = "capture:<capture_id>:<index>"` (a transfer's other legs add `Transfer::Creator`'s `-inflow` / `-source_fee` suffixes; an expense or income fee adds `-fee`), so confirming again returns the same Capture with the same `entry_ids` (200, no duplicates; operations sent with a repeat confirm are ignored). Response `200` with Capture `status: confirmed`. A `needs_input` capture → `409 capture_needs_input`; a discarded one → `409 capture_not_editable`.

### Validation errors
A `422 validation_failed` from PATCH or confirm keeps the usual shape. `errors` lists the technical per-operation messages (`"operations[0].to_account_id has a different currency (USD); use kind exchange"`). When the first problem is one the server knows by code, `message` is that problem in the person's words, in the capture's locale; otherwise it's a generic line ("Capture operations are invalid"). Known problems are also listed in `details`, so a client can explain them in its own words:

```json
{
  "error": "validation_failed",
  "message": "Trust Wallet (USDT) and RedotPay (USD) use different currencies. Say how much arrived, or record it as an exchange.",
  "errors": ["operations[0].to_account_id has a different currency (USD); use kind exchange"],
  "details": [{
    "operation_index": 0, "field": "to_account_id", "code": "currency_mismatch",
    "message": "Trust Wallet (USDT) and RedotPay (USD) use different currencies. Say how much arrived, or record it as an exchange.",
    "account": { "id": "uuid", "name": "Trust Wallet", "currency": "USDT" },
    "to_account": { "id": "uuid", "name": "RedotPay", "currency": "USD" }
  }]
}
```

| code | When | Extra fields |
|---|---|---|
| `currency_mismatch` | a `transfer` between accounts in different currencies | `account`, `to_account` |
| `same_currency` | an `exchange` between accounts in the same currency | `account`, `to_account`, `currency` |
| `currency_not_source` | a `transfer` / `exchange` whose `currency` isn't the source account's | `account`, `to_account`, `currency` (the operation's) |

`details` is left out when no problem has a code. The app maps the codes to its own en/ru text and otherwise shows the first `errors` entry; Siri speaks a short English reason the same way.

### `POST /api/v1/captures/:id/undo`
For `auto_saved` / `confirmed` captures younger than 7 days (counted from `created_at`): deletes the created entries (transfers included), clears `entry_ids` and sets `status: discarded`. Older captures → `409 undo_window_expired`. Undoing an undone capture returns it again (200); undoing a draft → `409 capture_not_undoable`.

### `DELETE /api/v1/captures/:id`
Discards a `draft`, `needs_input` or `failed` capture (`204`). Saved captures → `409 capture_not_editable` (use undo).

## Auto-save policy (server side)
A capture is saved without confirmation only when **all** of these hold:
1. `mode=auto` and the user setting `capture_auto_save` (`users.preferences["capture_auto_save"]`) is on (default when unset: on for family admins, off for other members).
2. There are no `questions`, and every operation is `expense` or `income`. Transfers, exchanges and debts always need a confirm in v1.
3. Every operation has `confidence ≥ 0.85` **and** `recurring_match.matched`. A match means at least 3 entries in the last 90 days with the same category and account, and the amount within ±50% of their median.
4. The amount plus its fee is at most 500 TMT or 50 USD equivalent per operation (configurable). Big amounts always ask.

Thresholds live in one place (`Capture::AutoSavePolicy`) with constants that can be overridden per family later. For rule 3, "entries" means transactions on the same account with the same category, currency and direction, dated within 90 days before the operation's date. For rule 4, a fee in another currency is converted to the operation's currency with the rate table; then TMT and USD totals are compared with their own limit, other currencies are converted to USD, and a missing rate means "ask". Auto-saved captures appear in the recent list with an Undo button; they get `auto_saved: true` and `confirmed_at` set to the save time.

## Parser contract (A4b)
`Capture::Parser#call(capture) → { operations:, questions:, speech: }`
- A parser may add `parser:` (one of the values in the Capture's `parser` field) to its result; the LLM parser returns `server:llm`, the phone's operations (`Capture::DeviceParser`) their `device:*` value, and a result without it is recorded as `server:stub`.
- Field checks live in `Capture::OperationSanitizer` and the context in `Capture::ParseContext`, shared by the LLM parser, phone operations and the context endpoint. `OperationSanitizer#operations` also returns the questions its checks raise (how much arrived on an exchange without a rate; how much of an open debt a repayment covered); the LLM parser puts them before the model's own and keeps them even when every operation looks confident.
- The prompt tells the model that money between the person's accounts in different currencies is `exchange`, with `to_amount` only when the sentence says what arrived.
- `Capture.parser` returns the parser in use; A4b swaps in its class there. Until then `Capture::Parser` is a stub that returns an empty draft, which a client can fill in with PATCH. The parser reads `capture.input_text` and `capture.answers` (`[{ "question_id", "text" }]`). It runs outside any database lock. If it raises (or returns more than 20 operations), create keeps the capture as `failed` and writes a `DebugLogEntry` (category `capture`, source `capture_parser`) with the cause. A call must finish well within 2 minutes, the point after which a retry treats a `parsing` capture as abandoned.
- The parser should leave out fields a kind refuses (see the table above), or confirm returns `422`.
- `speech` from the parser is used as returned right after a parse. After PATCH, confirm, auto-save or undo the server writes it from the operations' summaries (`config/locales/models/capture/`).
- One structured-output LLM call (JSON schema = the Operation schema). It doesn't use the assistant's tool loop. The provider is chosen by `Capture::LlmProviderChain` (see "Provider choice").
- **Provider choice.** A family whose own AI key (`FamilyAiKey`: Gemini or OpenAI, managed in Settings → AI key and at `/api/v1/family_ai_key`; see `docs/personal/ai-keys-and-usage.md`) serves `parse_capture` is parsed only with that key and its model, and the person's AI switch still applies. Its `llm_usages` rows carry `metadata["key"] = "family"`, so the platform's daily quota leaves them out. If the key itself fails, the capture fails with `family_ai_key_failed`; it never falls back to the platform key. Otherwise the platform's routes for `parse_capture` are tried in order (`Ai::Router#resolve` → `Ai::Plan#routes`, only OpenAI-compatible endpoints, each with its endpoint's extra headers and timeout), moving to the next route when one doesn't answer, times out or returns a 5xx; each move writes a `warn` `DebugLogEntry`. Any other failure, or the last route failing, fails the capture with `parse_failed`.
  - **The backup chain has nothing to fail over to yet.** Today's setup gives `parse_capture` one OpenAI-compatible route. A failover needs a second compatible endpoint in the route, or an Anthropic `parse_capture` (not built), before a down provider is covered.
- Context sent: today's date and timezone; accounts (id, name, type, currency, and whether it's the default for everyday spending in its currency); categories; merchants; counterparties (A3); the latest manual rates; a currency glossary (manat/манат→TMT, dollar/бакс/$→USD, usdt/tether→USDT).
- Defaults: everyday spending comes from the family's everyday cash account in the operation's currency (e.g. `Cash (TMT)`, `Cash (USD)`). Savings accounts are used only when they're named.
- When something is ambiguous (a person or an account? a debt, a repayment, or a payment?), return a question rather than guessing.
- Tests use a fake parser (`test/support/capture_test_helper.rb`). The real one is checked with `bin/rails capture:eval` against `test/fixtures/capture_eval.yml`.

## Family AI key
`GET / PUT / DELETE /api/v1/family_ai_key` (also Settings → AI key). Family admins only; `PUT` and `DELETE` need `read_write`, `GET` needs `read`. Other users get `403 forbidden`.
- `PUT { "family_ai_key": { "provider": "gemini" | "openai", "api_key": "...", "model": "...", "features": [...] } }` adds the key (`201`) or replaces it (`200`). `model` is optional (`gemini-2.5-flash` / `gpt-4.1-mini`, also when the provider changes). `features` lists the AI features the key serves (all of them on a new key); see `docs/personal/ai-keys-and-usage.md`. The base URL comes from the provider (Gemini's OpenAI-compatible endpoint or OpenAI's) and can't be set. The key is checked with a tiny chat request first, outside any database transaction; a key the provider refuses returns `422 validation_failed` with the reason in `errors`, and the saved key stays.
- Without `api_key`, a saved key keeps its key and provider and changes only `features` (and `model`, checked again). Changing `provider` needs `api_key` (`422` otherwise), and so does adding a key.
- `GET` returns `{ "provider", "model", "api_key_last4", "features", "last_verified_at", "created_at", "updated_at" }`, or `404` when the family has no key. The key itself is never returned.
- `DELETE` removes it (`204`); every feature goes back to the platform's AI.

## Debt kinds (A3 hook)
Confirm dispatches debt kinds in one place, `Capture::Recorder#record_debt`, to A3's recorder (`docs/personal/people.md`):

```ruby
Counterparty::DebtRecorder.new(family:).call(
  kind:, account:, counterparty:, amount:, currency:, date:,
  notes: nil, rate: nil, idempotency_key: nil
) # => [outflow Entry, inflow Entry]
```

- `kind` is the operation's kind; `account` is the resolved `Account` for `account_id`; `counterparty` is `{ id: }` when the operation has an id, otherwise `{ name: }`; `amount`, `currency`, `date`, `notes` and `rate` come from the operation (`rate` is the price of one unit of `currency` in the account's currency); `idempotency_key` is `"capture:<capture_id>:<index>"`.
- It runs inside confirm's database transaction, so an error saves nothing. `Counterparty::DebtRecorder::Error` (its subclasses included) → `422 validation_failed`; `ActiveRecord::RecordNotFound` (a counterparty id from another family) → `404 not_found`; `Money::ConversionError` and `ActiveRecord::RecordInvalid` → `422`.
- The recorder and its error class are looked up at runtime (`safe_constantize`); in a build without them, debt kinds return `422 unsupported_kind`.
- Undo deletes both legs. The person's debt account stays.

## Daily AI quota
Each family gets a free daily allowance of AI tokens on the instance's AI key: the instance setting `ai_daily_free_tokens` (Settings → Self-Hosting, default 60,000; a parse is about 1,700). It counts `llm_usages.total_tokens` for the family since midnight in the family's timezone (UTC when unset), failed requests included, except rows marked `metadata["key"] = "family"` (calls on the family's own key). Families with a super admin aren't limited (`Ai::Quota`).

Once it's spent, every AI feature on the platform key is unavailable to the family with the reason `quota_exceeded` until the reset: chat stops replying, background categorization and merchant detection skip. A create, a create retry or an answer then ends as a `failed` capture with `error.code: "quota_exceeded"` and `resets_at`, instead of an empty draft. It's a soft limit: requests already running when it runs out still finish.

A family's own AI key takes the features it serves out of the quota: they run on the key, never count and are never blocked. The features it doesn't serve still run on the platform key and stay limited. See `docs/personal/ai-keys-and-usage.md`.

## Limits (A4a)
At most 20 operations per capture; `text` up to 10,000 characters; `client_ref` up to 255.

## Client flows
- **App:** POST (mode auto) → show the cards → edit (PATCH) → Confirm. If auto-saved, show a toast with Undo.
  - Built so far (`mobile/lib/screens/quick_capture_screen.dart`, opened from the Home tab's "Log" button or the deep link `sureapp://capture`, optionally `?text=...` to prefill): POST → cards → Save (confirm) or Discard (DELETE); `needs_input` shows the first question with its options as chips and a free-text answer; `auto_saved` / `confirmed` show `speech` with Undo; `failed` shows `error.message` (the reset time for `quota_exceeded`) with Try again (`{ "answers": [] }`). Editing operations (PATCH) isn't in the app yet. The link opens after login and the biometric unlock; Android doesn't register the `capture` host yet.
  - Since phase 3 the screen sends through `CaptureCoordinator` (`docs/personal/ai-routing.md`): a sentence tier 0 or tier 1 (Apple Foundation Models, iOS 26+) is sure of goes as `operations` with `parser: "device:rules"` or `"device:apple_fm"`, the rest as text, and a capture that can't reach the server waits in the outbox ("Saved offline, will sync", with a pending count and Sync now). Unconfirmed captures (`GET /captures?status=draft` and `?status=needs_input`, newest 5 each) are listed under "Waiting for you"; tapping one opens it for Save, Discard or its question.
- **Parsed on the phone:** refresh `GET /captures/context` when its ETag changes; parse locally; POST with `operations` and `parser` (and a `client_ref`, so an outbox retry is safe). The response is handled like any other create. Tier 1's operations may carry `counterparty: { "id": null, "name": … }` (debt kinds), `to_account_id`, and `rate` or `to_amount` (exchanges).
- **Phone result below 0.85:** the text is sent for the server's parse. If the capture comes back `failed`, the phone sends the same `client_ref` again with its own operations (the retry re-parses a failed capture with them, so this also works over the daily quota); if it comes back a `draft` with no operations, the phone puts its operations on it with `PATCH`. Otherwise the server's capture stays.
- **Outbox:** a queued capture is the same POST (same `client_ref`, text, and the phone's operations when it had sure ones), sent later. Create is idempotent on `client_ref`, so a request that timed out after reaching the server returns the capture made meanwhile. Whatever comes back is left as it is: a draft waits for the person in the app.
- **Siri / App Intent:** POST (source `siri`, mode auto), with phone operations when Siri AI's own fields, tier 0 or tier 1 is sure. If the result is `auto_saved`, Siri says the `speech` text. If it's `draft`, `requestConfirmation(speech)` → confirm. If it's `needs_input`, Siri asks `questions[0].text` → `answer` → repeat. Without a reachable server Siri queues the capture and says "Saved offline, I'll sync it."
- **Share target:** POST with files (mode draft) → open the app on the draft.

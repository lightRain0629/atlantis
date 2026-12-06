# Capture API (personal fork)

Turns what the user says, types or photographs ("borrowed 120 TMT from Batyr", a receipt photo) into finance records. Each capture is parsed into **operations**. Depending on the auto-save policy, it is either saved straight away or returned as a **draft** for the user to confirm.

Clients: the Flutter app (capture screen), the iOS App Intent / Siri AI action, an iOS Shortcut, and the Android share target. All of them use only this API.

Status: **contract v1**. Tasks that implement it: A4a (model, endpoints, confirm), A4b (LLM parser), A3 (debt kinds), A4c (files). If a change is needed, update this file in the same PR and say so in the PR description.

## Conventions
- Base path `/api/v1/captures`. Auth works as in the rest of `/api/v1` (`app/controllers/api/v1/base_controller.rb`): `X-Api-Key` or an OAuth bearer token. `GET` needs the `read` scope; everything else needs `read_write`.
- Errors use the existing shape `{ "error": "<code>", "message": "...", "errors": ["..."] }`.
- Amounts are **positive decimal strings** (`"120.00"`). The operation `kind` says which direction money moves. Currencies are ISO codes from `config/currencies.yml` (`TMT`, `USD`, `USDT`, `EUR`…).
- Dates are `YYYY-MM-DD` in the family's timezone (`families.timezone`). If the user doesn't say a date, it's today in that timezone.
- Everything is scoped to `Current.family`. Account, category, merchant, tag and counterparty IDs from another family are rejected (`404 not_found`, never revealing that the ID exists).

## Resources

### Capture
```json
{
  "id": "uuid",
  "status": "draft",
  "source": "app",
  "input": { "text": "coffee 25 manat", "files": [{ "id": "uuid", "filename": "receipt.jpg", "content_type": "image/jpeg" }] },
  "operations": [Operation],
  "questions": [Question],
  "speech": "Expense 25 TMT · Coffee · Cash (TMT). Save?",
  "auto_saved": false,
  "entry_ids": [],
  "created_at": "2026-12-03T10:15:00Z",
  "confirmed_at": null
}
```
- `status`: `draft` (waiting for confirm) · `needs_input` (has `questions`; it can't be confirmed until they're answered) · `auto_saved` (records created without confirmation) · `confirmed` · `discarded`.
- `source`: `app` | `siri` | `shortcut` | `share` | `api`. Used for analytics and auto-save policy.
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

- `rate` is optional on every kind. When the operation currency differs from the account currency, it becomes the transaction's stored rate (`Transaction#exchange_rate`). On `exchange` it's the transfer's custom rate. If it's missing, the rate table is used (manual rates first, see A1).
- `fee`: `{ "amount": "1.00", "currency": "USD" }`. It's charged to the source account (for transfer and exchange, `Transfer::Creator`'s source fee).
- `counterparty`: `{ "id": "uuid" | null, "name": "Batyr" }`. With `id: null`, confirm matches the name or an alias, or creates the counterparty. Debt kinds are saved by `Counterparty::DebtRecorder`, with the operation's `amount`/`currency`/`rate` and `idempotency_key = "capture:<capture_id>:<index>"`; see `docs/personal/people.md`. A debt in another currency than `account_id`'s uses `rate` as the price of one unit of the debt currency in the account's currency. If the key was already used for a different request, the recorder raises `Counterparty::DebtRecorder::IdempotencyMismatch`, which confirm returns as 422.
- `confidence` (0–1) and `recurring_match` are written by the parser. Clients show them; the server uses them for auto-save.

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
| `client_ref` | string | Idempotency for the request itself. The same `client_ref` from the same user returns the existing capture (200) |

Response `201` with a Capture whose status is `draft`, `needs_input` or `auto_saved`.

### `GET /api/v1/captures` · `GET /api/v1/captures/:id`
The list is the user's captures, newest first, paginated like the other index endpoints. Filter with `status=`. The app's "recent / undo" list uses it.

### `PATCH /api/v1/captures/:id`
`{ "operations": [Operation] }` replaces the whole operations list after the user edits it. Allowed only in `draft` / `needs_input` (otherwise `409 capture_not_editable`). The same validation as confirm applies, without saving anything.

### `POST /api/v1/captures/:id/answer`
`{ "answers": [{ "question_id": "q1", "text": "Lent to him" }] }` re-parses with the answers added to the context and returns the updated Capture (it may now auto-save). Siri uses this for its follow-up question.

### `POST /api/v1/captures/:id/confirm`
Optional `{ "operations": [...] }` (works like PATCH, then confirms). It creates every record **in one database transaction**, and if one operation fails, nothing is saved. Each created entry gets `idempotency_key = "capture:<capture_id>:<index>"`, so confirming again returns the same Capture with the same `entry_ids` (200, no duplicates). Response `200` with Capture `status: confirmed`.

### `POST /api/v1/captures/:id/undo`
For `auto_saved` / `confirmed` captures younger than 7 days: deletes the created entries (transfers included) and sets `status: discarded`. Older captures → `409 undo_window_expired`.

### `DELETE /api/v1/captures/:id`
Discards a `draft` / `needs_input` capture (`204`).

## Auto-save policy (server side)
A capture is saved without confirmation only when **all** of these hold:
1. `mode=auto` and the user setting `capture_auto_save` is on (default: on for the family admin, off for other members).
2. There are no `questions`, and every operation is `expense` or `income`. Transfers, exchanges and debts always need a confirm in v1.
3. Every operation has `confidence ≥ 0.85` **and** `recurring_match.matched`. A match means at least 3 entries in the last 90 days with the same category and account, and the amount within ±50% of their median.
4. The amount is at most 500 TMT or 50 USD equivalent per operation (configurable). Big amounts always ask.

Thresholds live in one place (`Capture::AutoSavePolicy`) with constants that can be overridden per family later. Auto-saved captures appear in the recent list with an Undo button.

## Parser contract (A4b)
`Capture::Parser#call(capture) → { operations:, questions:, speech: }`
- One structured-output LLM call (JSON schema = the Operation schema). It doesn't use the assistant's tool loop. The provider comes from Sure's LLM config (`gemini-3.8-flash` through the OpenAI-compatible endpoint for now; later a local or open-weight model through the same interface).
- Context sent: today's date and timezone; accounts (id, name, type, currency, and whether it's the default for everyday spending in its currency); categories; merchants; counterparties (A3); the latest manual rates; a currency glossary (manat/манат→TMT, dollar/бакс/$→USD, usdt/tether→USDT).
- Defaults: everyday spending comes from the family's everyday cash account in the operation's currency (e.g. `Cash (TMT)`, `Cash (USD)`). Savings accounts are used only when they're named.
- When something is ambiguous (a person or an account? a debt, a repayment, or a payment?), return a question rather than guessing.
- Tests use a fake parser. The real one is checked with `bin/rails capture:eval` against `test/fixtures/capture_eval.yml`.

## Client flows
- **App:** POST (mode auto) → show the cards → edit (PATCH) → Confirm. If auto-saved, show a toast with Undo.
- **Siri / App Intent:** POST (source `siri`, mode auto). If the result is `auto_saved`, Siri says the `speech` text. If it's `draft`, `requestConfirmation(speech)` → confirm. If it's `needs_input`, Siri asks `questions[0].text` → `answer` → repeat.
- **Share target:** POST with files (mode draft) → open the app on the draft.

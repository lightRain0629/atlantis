# People and debts (personal fork, A3)

Tracks money borrowed from and lent to people, per currency, with Sure's own accounts and transfers. It replaces per-person accounts plus a "Debt" category.

Status: **implemented**. A4a (capture confirm) calls `Counterparty::DebtRecorder` for the debt kinds.

## Model
- `Counterparty` (`counterparties`): family-owned, with `name` (unique per family, ignoring case), `aliases` (string array) and `notes`. `Counterparty.matching(name)` matches the name or any alias, ignoring case.
- Debt accounts are ordinary accounts with `accounts.counterparty_id` set. Each person has at most one of each per currency:
  - **Loan** (liability): what the family owes them.
  - **OtherAsset** (asset): what they owe the family.
- Net balance per currency = OtherAsset balance − Loan balance. Positive means they owe the family.
  - `Counterparty.balances_by_counterparty(accounts)` / `Counterparty#balances` read the accounts' synced `balance` column. The People list uses them.
  - `Counterparty#current_balances` computes today's balance from entries (`Balance::ForwardCalculator`, without saving), so a debt recorded a moment ago counts before its background sync has run. A person's page and settling use it.

## Recording: `Counterparty::DebtRecorder`
```ruby
Counterparty::DebtRecorder.new(family:).call(
  kind:, account:, counterparty:, amount:, currency:, date:,
  notes: nil, rate: nil, idempotency_key: nil
) # => [outflow_entry, inflow_entry]
```

| kind | Transfer (via `Transfer::Creator`) |
|---|---|
| `borrow` | person's Loan → `account` |
| `lend` | `account` → person's OtherAsset |
| `repay_debt` | `account` → person's Loan |
| `collect_debt` | person's OtherAsset → `account` |

- `account`: one of the family's own accounts, never a debt account.
- `counterparty`: a `Counterparty`, or a hash `{ name: }`, which is matched by name or alias and created if missing. `{ id: }` is also accepted, and is looked up within the family (`ActiveRecord::RecordNotFound` otherwise).
- `amount`: positive, in `currency`, which is the debt's currency. The person's account in that currency is created on first use, owned like `account`.
- `rate`: when `account` holds another currency, the price of one unit of `currency` in the account's currency. Without it, the rate table for `date` is used. `Money::ConversionError` is raised if there is no rate.
- `notes` go on both entries.
- `idempotency_key`: calling again with the same key and the same request returns the first call's entries. The key is looked up across the family. If the stored record differs in kind, person, account, currency, amount, rate (cross-currency) or date, the call raises `Counterparty::DebtRecorder::IdempotencyMismatch`, a subclass of `Error`. The capture API maps it to 422.
- Invalid input raises `Counterparty::DebtRecorder::Error`, with a message translated into the current locale.
- Two first-time calls with the same new name don't fail: the loser re-reads the winner's row.
- If the debt is dated on or before the account's opening anchor, the anchor is moved back to the day before, so it stays in the balance.

## Settling
`Counterparty#settle!(currency:, account:, date:, amount: nil, rate: nil, idempotency_key: nil)` works from balances computed from entries.
- `amount` is what moves through `account`, as a `collect_debt` or `repay_debt`. It must be positive and at most the net outstanding; blank means all of it. A larger amount raises a translated `Error`.
- A **full** settlement (blank amount, or exactly the net) first nets the two debt accounts when both sides owe something, with a transfer OtherAsset → Loan for the smaller side. Both accounts end at zero.
- A **partial** settlement only moves `amount`, with no netting.
- If both sides owe the same, a settlement only nets them.
- `idempotency_key`: a settlement already made with this key is returned instead of settling again. The settle dialog sends a key generated when it renders, so a double submit settles once. The legs carry `<key>:offset` and `<key>:payment`.

## Renaming and deleting
- **Renaming a person** renames their debt accounts that still carry the generated name (`"Batyr · owes me (USD)"`). Accounts the user renamed keep their names. Existing transfer entries keep the names they were created with ("Transfer to Batyr · owes me (USD)").
- **Deleting a debt account** deletes its entries and unlinks the transfers. The cash-side legs stay as ordinary (`standard`) transactions, so they then count as income or expense in budgets and reports. Delete the cash-side transactions too if the debt shouldn't count at all.
- A person can't be deleted while they still have debt accounts.

## Behaviour changes to upstream code
Needed so the account types the plan asked for behave correctly. Each is a one-line change:
- **A person's OtherAsset moves with transactions.** Upstream, non-cash accounts other than Loan are valued only by valuations, so a transfer into an OtherAsset did not change its balance. `Account#non_cash_balance_follows_transactions?` is true for loans and for a person's OtherAsset. `Balance::BaseCalculator` and the scheduled-entry projection use it. Other OtherAssets keep the upstream behaviour.
- **Repaying a person is not a loan payment.** `Transfer.kind_for_account` treats a person's Loan like any other liability (`cc_payment`, excluded from budgets and the income statement), not as `loan_payment` (counted as an expense). Borrowing wasn't income, so repaying shouldn't be spending.

## UI
- **People** in the main navigation (`/people`): each person's net balance per currency, with search over names and aliases.
- A person's page shows the balance per currency (owes you / you owe / net), a **Settle** button per currency, and the history of debt transfers.
- **Record** dialog: kind, amount and currency, the user's account (writable cash, card or crypto accounts), date, optional rate and notes.
- A user must be able to write to both their account and the person's debt account. Balances and history only include debt accounts the user can see.

![People](images/people-index.png)
![Person](images/people-person-show.png)
![Record](images/people-record-dialog.png)
![Settle](images/people-settle-dialog.png)

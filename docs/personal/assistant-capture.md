# Recording money from the assistant and MCP (personal fork)

The web assistant and any MCP client (Claude, ChatGPT, …) record money the same way the phone's quick capture does: the user says what happened, a capture parses it, and the records are saved once confirmed (or straight away, when the auto-save policy allows). The tools sit on the shared `Assistant.function_classes` registry, so chat and `/mcp` get the same ones.

Status: **implemented**. The capture contract is `docs/personal/capture-api.md`; people and debts are `docs/personal/people.md`.

## Tools
| Tool | Writes | What it does |
|---|---|---|
| `record_capture` | yes | `text` (the user's words) → a capture with `source: "assistant"`. `mode` is `auto` (default, the auto-save policy may save small familiar expenses) or `draft` (never saves without `confirm_capture`). Optional `operations` in the capture operation shape skip the server parser (`parser: "assistant"`), for a client that already worked out the records; they go through `Capture::OperationSanitizer` like the phone's. |
| `answer_capture` | no | Answers a `needs_input` capture's questions by id and parses it again (`Capture#answer!`). |
| `confirm_capture` | yes | Saves a draft (`Capture#confirm!`). Optional `operations` replace the parsed list; each one keeps the parsed fields it doesn't mention (matched by `index`), so a correction can be just `{ "index": 0, "amount": "30" }`. |
| `undo_capture` | yes | Deletes what a saved capture created (`Capture#undo!`, within 7 days) or discards a draft. |
| `get_captures` | no | The user's recent captures from every source, newest first; `status` filters `draft`, `needs_input`, `saved`, `discarded`, `failed`. |
| `get_people` | no | People with what is open per currency (`owes_me`, `i_owe`, `net`), from the debt accounts the user can see. `name` matches a name or alias. |

Every capture tool returns the same shape: `capture_id`, `status`, `text`, `operations` (`index`, `summary`, `kind`, `amount`, `currency`, `to_amount`, `to_amount_estimated`, `fee`, `date`, `name`, `counterparty`, `confidence`, `explanation`), `questions` (`id`, `text`, `options`) and `next_step`, a sentence telling the model what to do now (ask the questions, ask for confirmation, or say what was saved). Errors are `{ success: false, error:, message: }`, with the capture error codes of the API (`capture_needs_input`, `capture_not_editable`, …) and `capture_not_found` for an id that isn't the user's.

- **Saved captures list their records.** A confirmed or auto-saved capture also returns `records`: every entry it created, in order, with `entry_id`, `kind` (`transaction`, `transfer` for a transfer or debt leg, `fee`), `name`, `amount`, `direction` (`out`/`in`), `currency`, `account`, `category` and `date`. `next_step` says the fees are included, so the model doesn't add a fee the capture already recorded.
- **Estimated received amounts.** When an exchange's `to_amount` came from the rate table (`to_amount_estimated`, see `capture-api.md`), `next_step` tells the model to say it is an estimate, with the rate from `explanation`, and to ask how much actually arrived: on a draft it passes the real amount as `to_amount` to `confirm_capture`, which drops the flag and the estimate's explanation; on a saved capture it offers to undo and record it again.

The builtin assistant's instructions have a RECORD case: money the user describes goes to `record_capture`, and only what they confirmed is saved. Their tool rules also say to claim a change only when a tool result shows it (and to report each request in the turn as done or not), not to create a record a result already lists, and never to move an opening balance to make a current balance match. `set_opening_balance` says the same in its description and returns the current balance `from`/`to` when it moves.

- Only the user's own captures are found, as in the API.
- `record_capture` with text needs the `parse_capture` AI feature (the family's AI key, or a platform route). Without it the server parser is the stub, the capture is an empty draft, and the next step asks for the details or explicit `operations`.
- The API still accepts only the client sources (`Capture::CLIENT_SOURCES`) and device parsers; `assistant` is for the tools.

## Connecting an MCP client
- URL: `https://<host>/mcp` (production: `https://money.umyt.dev/mcp`). Sign-in is OAuth with dynamic client registration, so a client such as Claude only needs the URL; the user approves access in the browser. Any active user can connect, not only admins.
- Settings → MCP lists connected clients (linked in the nav for admins; members can open `/settings/mcp`).
- Upstream's tool reference is `docs/hosting/mcp.md`; the tools above come on top of it.

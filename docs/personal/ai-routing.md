# AI routing, quotas and family keys (personal fork)

How a capture sentence gets parsed when Atlantis is open to other people: on the phone when the phone can, in the cloud when it can't, and queued when neither the network nor the server is there. Also how cloud AI use is paid for and how exchange rates work with many families.

Status: agreed 2026-12-07. Phases 1, 2 and 5 are built on the server; phase 3 (tier 0, the context cache, the outbox, fail-fast requests and the circuit breaker) and phase 4 (tier 1 with Apple Foundation Models, Siri AI's structured fields, keeping the better of phone and server) on the phone. Phase 6 is not built. Each section says what's built. The details of built parts live in their own docs:
- `ai-keys-and-usage.md`: the daily quota, the family's own key and the usage views
- `capture-api.md`: captures, phone-parsed operations and the parse context
- `per-transaction-rate.md` and `manual-exchange-rates.md`: rates

## Decisions
- **Exchange rates stay instance-wide; only the super admin sets them** (option A). The per-transaction rate covers anyone whose real rate differed (option B). There are no per-family rate tables.
- **Cloud AI on the instance's key is limited by a daily token quota per family.** A family can add its own Gemini or OpenAI key and choose which features it serves. Calls on that key never count against the quota and are never blocked by it.
- **Parse as cheaply as possible first.** On-device parsing costs nothing and works offline. The cloud is for hard sentences and phones that can't parse.
- **The server always validates and saves.** Wherever operations were parsed, they go through the same checks (`Capture::OperationSanitizer`) before anything is recorded.

## The parse ladder
Each capture takes the first tier that can handle it:

| Tier | Where | Used when | Built |
|---|---|---|---|
| 0. Rules + history | Phone, plain code | Always tried first, every phone, offline | Yes, in Dart and Swift (see "Tier 0 on the phone") |
| 1. Apple Foundation Models | Phone | `SystemLanguageModel.default.availability == .available` and the input language is in `supportedLanguages` | Yes, iOS 26+: Siri in Swift, the app through the `atlantis/apple_fm` channel (see "Tier 1 on the phone") |
| 2. Own small model | Phone | Downloaded (opt-in, Wi-Fi), enough RAM, not Low Power Mode, not thermally throttled | No (phase 6, only if needed) |
| 3. Server LLM | Cloud | Phone can't parse, the result is low-confidence, or the sentence needs follow-up questions | Yes: `Capture::LlmParser` |
| 4. Queue | Phone | No network or no server | Yes: the app's and Siri's outboxes |

- **Tier 0** uses amount + currency word + category keyword, plus "last time *coffee* went to Coffee / Cash (TMT)" from the family's own entries. Keyword lists in en, ru and tk.
- **Tier 1** uses guided generation (`@Generable`) into the Operation shape. Don't hard-code devices or languages; ask at runtime. Siri AI can also fill the tool intent's fields itself if accounts and categories are exposed as `AppEntity` queries.
- **Tier 2** is a 1–4B model in 4-bit through llama.cpp or MediaPipe.
- **Tier 4:** Siri says "Saved offline, I'll sync it."
- **Android** fills tier 1 with Gemini Nano (ML Kit GenAI) where the phone supports it; otherwise it uses the same ladder without tier 1.
- **Siri runs without the Flutter app,** so tier 0 is needed in Swift as well as in Dart.

### Choosing the tier on the phone
```
tier 0 confidence ≥ 0.85                          → use tier 0
tier 1 available and language supported           → tier 1
tier 2 downloaded and device capable              → tier 2
online and server not marked down                 → tier 3
otherwise                                         → tier 4 (queue the raw text)

on-device result < 0.85 and online                → also send the text to tier 3 and keep the better result
```
Decide by what the device reports (model availability, `ProcessInfo.physicalMemory`, `thermalState`, `isLowPowerModeEnabled`), never by device name.

**Built** (phases 3 and 4; tier 2 isn't there):
```
Siri AI filled enough fields (amount and kind)        → that operation is the first rung (parser device:apple_fm)
tier 0, then tier 1: first confidence ≥ 0.85, reachable → send its operations
server reachable (online, breaker closed)              → send the text (tier 3), keeping the best device result below 0.85
  … the capture comes back failed (parse error, family key, quota) → send the same client_ref again with the phone's operations
  … it comes back a draft with no operations (no AI on the server)  → PATCH the phone's operations onto it
  … anything else (operations, a question, auto-saved)              → keep the server's
otherwise                                              → outbox, with the operations when ≥ 0.85
a send that can't reach the server                     → outbox, same client_ref
```
"Keep the better result" means the server's parse wins whenever it produced something, because it's the bigger model and it can ask a question; the phone's operations are used only when the server couldn't parse. A result below 0.85 never auto-saves, so it comes back as a draft to confirm. `ServerReplyCheck` (Swift) and `CaptureServerReplyCheck` (Dart) hold the rule. Offline, a result below 0.85 isn't queued with the text: the server parses the text when the outbox is sent.

**The tier seam.** Each on-device tier implements one interface, and the ladder asks them in order and takes the first result at or above 0.85:
- Swift: `protocol CaptureDeviceTier { var parser: String; func parse(_ text:, context:, today:) async -> DeviceParseResult? }` in `mobile/ios/AtlantisCaptureCore/Sources/AtlantisCaptureCore/DeviceParse.swift`; `CaptureLadder.run` in `CaptureLadder.swift` returns the usable result, the fallback and a trail (each tier's confidence and time, written to the log). `CaptureTiers.ladder(prefilled:)` (`mobile/ios/Runner/Capture/CaptureTiers.swift`) builds `[PrefilledTier (Siri AI's fields), RulesTier(), ModelTier(AppleFoundationLanguageModel)]` for `CapturePipeline.submit`.
- Dart: `abstract class CaptureDeviceTier` in `mobile/lib/services/capture/capture_device_tier.dart`; `CaptureLadder(tiers: [CaptureRulesTier(), CaptureAppleFmTier()])` in `capture_ladder.dart` (the default), passed to `CaptureCoordinator`.

### Tier 0 on the phone (built)
`CaptureTier0Parser` (Dart, `mobile/lib/services/capture/capture_tier0_parser.dart`) and `Tier0Parser` (Swift, `mobile/ios/AtlantisCaptureCore`) are step-for-step copies. Both run the shared vectors in `mobile/test/fixtures/capture_tier0_cases.json` (94 cases in en, ru and tk, 29 of them sentences tier 0 must leave alone), and both check their word lists against `mobile/test/fixtures/capture_tier0_lexicon.json`, so the two can't drift.
- **What it records:** one expense, one income, or one transfer between two of the person's own accounts in the same currency named in the sentence ("1k tmt from savings to cash", "с halk bank card на наличные", "nagtdan halk bank card"), or one debt with a known person (below). Never exchanges (two accounts in different currencies, even with a word like "transfer": the server makes those an exchange), new people, money to a person that isn't a debt (sent, gave, a known person on spending), two amounts or two currencies; those go to the server.
- **Debts.** The lexicon's `debt_cues` name a kind by words that must all appear: "lent", "paid back", "взял в долг", "одолжил у", "karz berdim", "gaýtardym"… The longest matching cue wins; cues of different kinds tied at that length are left alone. The cue is said from the writer's side and is reversed when the writer is the one paid or lent to: a "me" word (me, мне, меня) or a known person named as is before the verb ("Batyr lent me 50" and "Arslan borrowed 200" are a borrow and a loan). Turkmen cues are `fixed`: the verb ending already says who gave ("karz berdim" I lent, "karz berdi" he lent me, "gaýtardy" he paid back). The person must be one known counterparty, matched by name or alias with a case ending of up to three letters ("Batyrdan", "Батыру", "Merdana"), and goes out under its own name. Another block word, or a spending, income or transfer word outside the cue, leaves the sentence to the server. Account, currency and date are read as for spending: a named account, else the everyday one; no currency word means the family currency at 0.8. Debts never auto-save on the server, so the person always confirms them.
- **Amount:** `25`, `25.5`, `25,5`, `1,000`, `1.000,50`, `1k`, `1.5k`, `1 тыс`. **Currency:** words in en, ru and tk (manat/манат/TMT, $/usd/доллар/бакс, usdt/tether, €/eur/евро, ₽/рубль, ₺/lira), `m` right after the amount; it must be one some account holds.
- **Category:** a history name in the sentence first ("starbucks" → its category and account), then a category name, then keyword groups (coffee/кофе/kofe → the family's Coffee category, taxi/такси/taksi → Transport…). Two different categories → nothing.
- **Account:** a named account (full name, the name without "(TMT)", cash aliases such as наличные/nagt, the Turkmen "-dan" ending for "from"), else history's account in that currency, else the everyday account for the currency.
- **Confidence:** 0.9 at most (device tiers are capped until they're proven); 0.8 without a currency word or with a guessed kind; 0.7 without a category. Only 0.85 and above is sent as operations, so "coffee 25" (no currency) still goes to the server when it's reachable.
- **Date:** today on the phone, or yesterday for yesterday/вчера/düýn.

### Tier 1 on the phone (built)
The model code is in the Swift core package, so `swift test` covers it and the Runner target compiles the same files.
- **Gate.** `ModelTier` runs only when the model reports `.available` and supports the sentence's language. `CaptureLanguage.detect` picks the language: Cyrillic is Russian; Turkmen is spotted by its letters (ň ý ä ž) and common words, because Apple's recognizer reads it as Turkish; anything else goes to `NLLanguageRecognizer` with a lean towards English. On this Mac (macOS 27.0.1) the model lists English but not Russian or Turkish/Turkmen. Russian is allowed anyway (`AppleFoundationLanguageModel.measuredLanguages`) because the bench measured it as good (6 of 7 core, nothing wrong sent); Turkmen sentences skip tier 1. Nothing is decided by device name.
- **Guided generation.** `AppleFoundationLanguageModel` builds a `DynamicGenerationSchema`: kind (the eight kinds plus `unclear`), amount, and currency, account, to_account, category and contact each limited to the cached context's values (`ModelSchema`); a person not in the context is `(someone else)` with the name in `new_contact`. Greedy sampling, at most 400 tokens, a fresh session per parse; the quick capture screen prewarms one. The prompt (`ModelPrompt`) is the server parser's rules, cut down and worded as bookkeeping: wording about "a person's money" and "personal finance" trips the model's guardrails ("May contain sensitive content") on about half the sentences.
- **Timeout.** 5 s on the phone (`ModelTier.defaultTimeout`), returned at the deadline even if the model ignores cancellation; the Dart side waits 6 s for the channel. A guardrail refusal, an error or the timeout is "no result".
- **Checks and confidence** (`ModelDraftResolver`). The model isn't asked for a confidence. Each draft is checked against the words: the amount must be a number in the sentence; a currency word must match; an account the words don't name is only kept when it's the everyday one (an unnamed savings account becomes the everyday one); "savings" in dollars picks Savings (USD); a person must be in the words ("B" isn't Batyr). A contradiction drops the whole result. Then: 0.9 at most; 0.8 when the currency or account was guessed, or plain spending/income has a debt word or a known person in it; 0.8 for exchanges and debts, so the server parses those whenever it's reachable; 0.7 without a category. When tier 0's debt cues say a direction (`Tier0Parser.debtKind`), a debt draft takes it (models flip lend and borrow), and a draft that isn't a debt at all drops the result. With a new person and no "I", "me" or verb first, the cues can't tell who acted and the model's kind stays. The date comes from the words (yesterday/вчера/düýn), not the model.
- **Siri AI fields.** `LogMoneyToolIntent` has optional amount, currency, kind (`CaptureKindOption`), account, category and person parameters. Accounts, categories and people are `AppEntity` types whose queries read the cached parse context (`CaptureEntities.swift`; people have no ids in the context, so the name is the id). When Siri fills at least the amount and kind, `StructuredCapture` builds the operation with the same resolver (Siri's amount, currency and account count as said) and it goes first in the ladder, as `device:apple_fm`; otherwise the sentence goes down the ladder as before.
- **Flutter.** `CaptureAppleFmTier` calls `availability`, `prewarm` and `parse` on `atlantis/apple_fm` (`AppleFMChannel.swift`) with the app's cached context. On Android, the web, iOS before 26 or a phone without Apple Intelligence it answers "unavailable" once and the ladder skips it. Android's Gemini Nano tier isn't built.
- **Mac bench.** `swift run -c release capture-fm-bench` in `mobile/ios/AtlantisCaptureCore` runs the tier 2 spike's 28 cases (`Bench/cases.json`, en/ru/tk) against `Bench/context.json` and scores them like the spike: `--ungated` skips the language gate, `--ladder` runs tier 0 first. Results on 2026-12-11 (M-series Mac, macOS 27.0.1): gated, 14 English cases ran and 14 were skipped as unsupported; core 12/14, full 12/14; 6 sent at ≥ 0.85, none wrong; median 2.2 s, max 3.5 s per parse. Ungated: core 22/28, debt kind right on 5 of 9 debts it answered; 13 sent at ≥ 0.85, none wrong.
  - After tier 0 debts, the debt-direction check and Russian allowed (same day): gated, 21 ran (7 Turkmen skipped), core 20/21, debt kind right on 6 of 6; 10 sent, none wrong; median 2.4 s. Ungated: core 25/28, debt kind right on 8 of 8. Ladder (tier 0 first): core 24/28 (was 18/28), 19 sent at ≥ 0.85 (was 12), none wrong; tier 0 answers in a few milliseconds.

### What the phone keeps (built)
- **Parse context cache:** from `GET /api/v1/captures/context`, refreshed by sending its `ETag` back in `If-None-Match` (304 when unchanged). Refreshed when the app opens or resumes, when the quick capture screen opens, when the phone comes back online and after a capture that reached the server; never awaited by a capture. The app keeps it in its own sqflite database (`atlantis_capture.db`); iOS keeps a JSON file in the app group container (`Library/Application Support/Capture/`), which Siri and the app share.
- **History index:** the context's `history`, read by tier 0.
- **Outbox:** queued captures with their `client_ref`, text, source, locale and, when tier 0 was sure, its operations. Retrying is safe because create is idempotent on `client_ref` and confirm writes idempotency keys. The app's outbox is a table in `atlantis_capture.db`; Siri's is `capture-outbox.json` in the app group container. They're separate: the app sends its own, and the native side sends Siri's each time the app becomes active.

## Network and server availability
- **Fail fast** (built). Connecting gives up after 4 s on both sides. The app's whole request has 30 s for a server parse and 15 s otherwise. For Siri, `CaptureClient` has 8 s for a server parse and 6 s otherwise, including any wait on `409 capture_in_progress`. URLSession has no connect timeout, so `FailFastTransport` treats a request as connected once its body bytes are sent and cancels it otherwise. A request that times out after connecting is queued with its `client_ref`, so the later retry returns the capture the server made meanwhile.
- **Circuit breaker** (built). Two connection failures, timeouts or 5xx answers in a row (not `parse_failed` / `family_ai_key_failed`, which are answers) mark the server down for 60 s; each failed trial after that doubles it, up to 10 minutes; a success resets it, and so do the connection coming back and the app returning to the foreground. While it's open, captures queue at once and the outbox waits (the app's Sync now sends anyway). The app keeps it in memory; iOS keeps it in the app group, so it survives between Siri runs.
- **Sync on reconnect** (built). The outbox is sent oldest first and stops at the first capture that can't reach the server. The app sends it when connectivity comes back, on resume, when the quick capture screen opens, after a capture that got through, and on Sync now. iOS sends Siri's when the app becomes active and after a Siri capture that reached the server. If the server refuses a capture's phone operations (a 4xx), it's sent again as text only; refused text is dropped. A queued capture that comes back as a draft (or with a question) stays that way: the quick capture screen lists it under "Waiting for you" to confirm, and Siri never confirms later on its own.
- **Online check** (app). The phone counts as online on any interface but none. iOS reports a VPN as `other`, which used to count as offline, so every capture on a VPN was queued and the transaction form said it would sync later. The app re-checks the connection when it returns to the foreground, instead of trusting the last change event.
- **Balances after a change** (app). A record from the form, a delivered capture and anything sent later from a queue reload accounts and net worth from the server at once and again 3 s later, since the server recalculates balances in a background job (`AccountsProvider.refreshAfterMutation`, wired in `main.dart`). The app returning to the foreground also retries the form's unsent records and reloads balances, so Siri's records show up.
- **Known limits:** a capture queued as text only gets the date it's synced, because the server parses it then (operations from tier 0 or 1 carry the day it was said). The outboxes and the context cache aren't cleared on sign-out, so signing in to another account on the same phone would send the old outbox there. The widgets' Quick log presets don't use the outbox yet.
- **Server backup chain** (built, with nothing to fall back to yet). `Capture::LlmProviderChain` tries the platform's `parse_capture` routes in order and moves on after connection errors, timeouts and 5xx. Today the config has at most one OpenAI-compatible endpoint, so there is no second route. Failover starts working once a second compatible endpoint, or an Anthropic `parse_capture`, exists. A family's own key never falls back to the platform key.
- **Self-hosted model placement.** atlant-1 also runs Atlant Trading prod and has no GPU, so a CPU model there would be slow and would compete with prod. Self-hosted models go on a separate machine or serve only as a backup.

## Server changes for on-device parsing (built)
- `POST /api/v1/captures` accepts `operations` and `parser` (`device:rules`, `device:apple_fm` or `device:local_model`). The server skips its own parse and runs them through `Capture::OperationSanitizer`.
  - If none survive and there's text, the server parses it after all.
  - If only some survive, the capture stays a draft and is never auto-saved.
  - The client asserts its own `confidence`; auto-save trusts it, and the policy's other gates still apply.
- `captures.parser` records the tier: `server:llm`, `server:stub` or the device value.
- `GET /api/v1/captures/context` serves the parse context (`Capture::ParseContext`) with `history` and a `version`. Every list in it has a total order, so the version changes only when the data does.
- Only accounts the user can write to are offered and accepted.

## Daily AI quota and family keys (built)
See `ai-keys-and-usage.md`. In short:
- **Quota:** `Setting.ai_daily_free_tokens` (default 60,000) a day on the instance's key, counted from `llm_usages` in the family's timezone, leaving out rows marked `metadata["key"] = "family"`. A family with a super admin isn't limited. Over the quota, every platform-key feature reports `:quota_exceeded`. Captures fail with `quota_exceeded` and the reset time. Capture responses carry `X-Ai-Quota-Remaining` / `X-Ai-Quota-Reset`.
- **Family key:** one Gemini or OpenAI key per family, verified on save, stored encrypted. It serves the features the admin ticks: capture parsing, chat, categorization, merchants, bill setup and PDF import, all on by default. Those features run on the key even when the instance has no AI configured. A failing key asks the person to fix or remove it and never falls back to the platform key.
- **Usage:** `Ai::UsageSummary` shows the platform quota and the family key's tokens (today and 30 days, by feature, with estimated cost). Admins see it in Settings → AI key, members on the chats page, and the app reads it from `GET /api/v1/ai_usage`.
- **Open question:** background work (categorization, merchants) and interactive capture share one allowance, so a big bank sync can use up the day's quota. A separate share for the background lane is undecided.

## Exchange rates with many families (built)
- **Option A:** `User#manages_instance_settings?` lets only the super admin manage manual rates once a second real family exists. Tests pin this for the model, the API and the settings page.
- **Option B:** reports, summaries and balances use a transaction's own rate (`Transaction#exchange_rate`) before the rate table. The transaction drawer edits it, and splits keep it. Captures write it from the operation's `rate`. Known limits are in `per-transaction-rate.md`.

## Phases
| Phase | What | Status |
|---|---|---|
| 1 | Open-signup readiness: multi-family rates test, daily quota, family API keys | Done; the family key covers all LLM features, and usage views were added |
| 2 | Server: parsed operations on create, shared validator, backup chain, parser tier, context endpoint | Done; the backup chain has no second route yet |
| 3 | Phone, all devices: tier 0 rules + history, context cache, outbox, fast timeouts, circuit breaker | Done in Dart and Swift; not yet tried on the iPhone |
| 4 | Tier 1: Apple Foundation Models, or Siri AI filling structured fields through `AppEntity` queries | Done in Swift and through the app's channel; keeping the better of phone and server built; not yet tried on the iPhone |
| 5 | Option B: reports use the per-transaction rate | Done |
| 6 | Tier 2: own on-device model, only if usage shows the need | Not started |

## Open questions
- A per-user request rate limit on `/api/v1/captures` (Rack::Attack), on top of the token quota, to stop scripted abuse.
- Turkmen quality: whether tier 0 keyword lists plus Gemini are good enough, or Turkmen sentences need examples in the prompt.
- Whether device tiers should have their confidence capped until they're proven, so they don't auto-save on their own say-so. Tiers 0 and 1 cap themselves at 0.9 for now, and tier 1 keeps exchanges and debts at 0.8.
- Whether Apple Foundation Models answers inside a Siri intent that runs in the background (iOS rate-limits background use), and how long a parse takes on the iPhone. The Siri log line `capture ladder: …` shows each tier's time.
- A `captured_on` date on create, so a capture queued as text keeps the day it was said.

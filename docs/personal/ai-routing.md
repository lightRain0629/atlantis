# AI routing, quotas and family keys (personal fork)

How a capture sentence gets parsed when Atlantis is open to other people: on the phone when the phone can, in the cloud when it can't, and queued when neither the network nor the server is there. Also how cloud AI use is paid for and how exchange rates work with many families.

Status: agreed 2026-12-07. Phases 1, 2 and 5 are built on the server; phases 3, 4 and 6 (the phone) are not. Each section says what's built. The details of built parts live in their own docs:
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
| 0. Rules + history | Phone, plain code | Always tried first, every phone, offline | Server side only: the parse context's `history` |
| 1. Apple Foundation Models | Phone | `SystemLanguageModel.default.availability == .available` and the input language is in `supportedLanguages` | No |
| 2. Own small model | Phone | Downloaded (opt-in, Wi-Fi), enough RAM, not Low Power Mode, not thermally throttled | No (phase 6, only if needed) |
| 3. Server LLM | Cloud | Phone can't parse, the result is low-confidence, or the sentence needs follow-up questions | Yes: `Capture::LlmParser` |
| 4. Queue | Phone | No network or no server | No |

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

### What the phone keeps (not built)
- **Parse context cache:** from `GET /api/v1/captures/context`, refreshed by sending its `ETag` back in `If-None-Match` (304 when unchanged).
- **History index:** the context's `history` (recent entry names with their category and account), for tier 0.
- **Outbox:** queued captures with their `client_ref`. Retrying is safe because create is idempotent on `client_ref` and confirm writes idempotency keys.

## Network and server availability
- **Fail fast** (not built). Connect timeout 3–5 s, then queue. `CaptureClient` still waits up to 45 s.
- **Circuit breaker** (not built). After repeated failures, mark the server down for a short while (for example 60 s, growing) so the next capture queues at once.
- **Sync on reconnect** (not built). Send the outbox in order. A queued draft comes back as a draft for the user to confirm in the app; Siri doesn't confirm later on its own.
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
| 3 | Phone, all devices: tier 0 rules + history, context cache, outbox, fast timeouts, circuit breaker | Next, on the Mac (Flutter and Xcode) |
| 4 | Tier 1: Apple Foundation Models, or Siri AI filling structured fields through `AppEntity` queries | Not started |
| 5 | Option B: reports use the per-transaction rate | Done |
| 6 | Tier 2: own on-device model, only if usage shows the need | Not started |

## Open questions
- A per-user request rate limit on `/api/v1/captures` (Rack::Attack), on top of the token quota, to stop scripted abuse.
- Turkmen quality: whether tier 0 keyword lists plus Gemini are good enough, or Turkmen sentences need examples in the prompt.
- Whether device tiers should have their confidence capped until they're proven, so they don't auto-save on their own say-so.

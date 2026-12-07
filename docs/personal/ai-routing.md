# AI routing, quotas and family keys (personal fork)

How a capture sentence gets parsed when Atlantis is open to other people: on the phone when the phone can, in the cloud when it can't, and queued when neither the network nor the server is there. Also how cloud AI use is paid for (a free daily quota on the platform key, or the family's own key) and how exchange rates work with many families.

Status: **plan**, agreed 2026-12-07. Nothing here is built yet unless it says so. Each phase updates this file, and `capture-api.md` when the API changes, in the PR that ships it.

## Decisions
- **Exchange rates stay instance-wide; only the super admin sets them** (option A). The per-transaction rate covers anyone whose real rate differed (option B). There are no per-family rate tables.
- **Cloud AI is paid by a daily token quota per family** on the platform key. A family that adds its own API key isn't limited.
- **Parse as cheaply as possible first.** On-device parsing costs nothing and works offline. The cloud is for hard sentences and phones that can't parse.
- **The server always validates and saves.** Wherever operations were parsed, they go through the same checks as the LLM parser's output before anything is recorded.

## The parse ladder
Each capture takes the first tier that can handle it:

| Tier | Where | Used when | Notes |
|---|---|---|---|
| 0. Rules + history | Phone, plain code | Always tried first, every phone, offline | Amount + currency word + category keyword, plus "last time *coffee* went to Coffee / Cash (TMT)" from the family's own entries. Keyword lists in en, ru, tk. |
| 1. Apple Foundation Models | Phone | `SystemLanguageModel.default.availability == .available` and the input language is in `supportedLanguages` | Guided generation (`@Generable`) into the Operation shape. Don't hard-code devices or languages; ask at runtime. |
| 2. Own small model | Phone | Downloaded (opt-in, Wi-Fi), enough RAM, not Low Power Mode, not thermally throttled | A 1–4B model in 4-bit through llama.cpp or MediaPipe. Built last, and only if usage shows the need (phase 6). |
| 3. Server LLM | Cloud | Phone can't parse, the result is low-confidence, or the sentence needs follow-up questions | `Capture::LlmParser`, with the backup chain below. Counts against the quota unless the family has a key. |
| 4. Queue | Phone | No network or no server | Saved locally and sent when the server is back. Siri says "Saved offline, I'll sync it." |

Android fills tier 1 with Gemini Nano (ML Kit GenAI) where the phone supports it; otherwise it uses the same ladder without tier 1.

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

### What the phone keeps
- **Parse context cache:** the user's accounts, categories, people and the latest manual rates, the same data `LlmParser#context` builds. It's refreshed when the server says it changed (`updated_at` / ETag), not on every capture.
- **History index:** recent entry names mapped to their category and account, for tier 0.
- **Outbox:** queued captures with their `client_ref`. Retrying is safe because create is idempotent on `client_ref` and confirm writes idempotency keys (see `capture-api.md`).

## Network and server availability
- **Fail fast.** Connect timeout 3–5 s, then queue. Siri won't wait for the 45 s timeout `CaptureClient` uses today.
- **Circuit breaker.** After repeated failures, mark the server down for a short while (for example 60 s, growing) so the next capture queues at once instead of waiting again.
- **Sync on reconnect.** Send the outbox in order. A queued draft comes back as a draft for the user to confirm in the app; Siri doesn't confirm later on its own.
- **Server backup chain.** `Ai::Router#resolve` already returns an ordered list of allowed routes (`Ai::Plan#routes`). `LlmParser` should try them in order (Gemini, then self-hosted) instead of using `Provider::Registry.preferred_llm_provider`, and fall back to an empty draft at the end.
- **Self-hosted model placement.** atlant-1 also runs Atlant Trading prod and has no GPU, so a CPU model there would be slow and would compete with prod. Self-hosted models go on a separate machine or serve only as a backup.

## Server changes for on-device parsing
- **`POST /api/v1/captures` accepts parsed operations** (planned): `{ "text": "...", "operations": [Operation], "parser": "device:rules" | "device:apple_fm" | "device:local_model" }`. With operations present, the server skips its own parse, validates them, then auto-saves or returns a draft as usual. `capture-api.md` changes in the same PR.
- **One validator for every source.** `LlmParser`'s field checks (`sanitize_operation` and its helpers) move into a shared class, used for LLM output and phone output alike.
- **Record the tier.** Store `parser` on the capture, so we can see how many captures each tier handles and how often the user corrects them.
- **Serve the context.** An endpoint (or a field on an existing one) returns the parse context with a version, for the phone's cache.

## Daily AI quota
Applies to cloud AI on the **platform key** only. On-device tiers cost the server nothing and never count.

- **What counts:** `llm_usages.total_tokens` for the family since the start of today in the family's timezone (`families.timezone`). Every LLM call already writes these rows, and `index_llm_usages_on_family_id_and_created_at` makes the sum cheap. A local parse with the current prompt is about 1.5k prompt + 0.2k completion tokens.
- **Platform vs family key:** usage rows on a family key get `metadata["key"] = "family"` and are left out of the sum. A metadata field rather than a new column keeps the upstream table unchanged.
- **Limit:** one instance setting, `ai_daily_free_tokens`. Start at 60,000 (about 35 parses at today's size) and tune it from real usage. The super admin's family is exempt.
- **Where it's checked:** before each platform-key call, alongside `Ai.available?`. An exhausted quota makes the feature unavailable with the reason `quota_exceeded`. Background features (categorization, merchant detection) then skip, as they already do when AI is unavailable.
- **What the client sees:** a capture parsed in the cloud fails with a clear code (`quota_exceeded`) and the time the quota resets. Siri says the free AI limit for today is reached and offers to save it as a draft. Tier 0 and on-device tiers keep working. Responses also carry the remaining quota so the app can show it.
- **It's a soft limit.** Two requests at the same moment can both pass and overshoot by one parse. That's accepted; there's no reservation step.

## Family API keys
- **Model:** `FamilyAiKey` (planned, personal namespaced file): `family_id`, `provider` (`gemini` or `openai`), `api_key` (`encrypts`, as the bank-connection models do), `model`, `last_verified_at`. One per family.
- **Who:** family admins add, replace or remove it in Settings and through the API. The key is never shown again after saving, only its last 4 characters.
- **Verified on save:** a tiny test call; an invalid key isn't saved.
- **Known endpoints only.** The base URL comes from the provider choice, never from user input, so the server can't be pointed at an arbitrary host.
- **Use:** with a key, the family's calls go to its own provider and skip the quota. Phase 1 covers `parse_capture`; other AI features follow by giving that family its own route in `Ai::Config`.
- **Failure:** if the family's key fails (revoked, out of credit), the call doesn't silently move to the platform key. The user gets a clear error asking them to fix the key, or remove it to go back to the free quota.

## Exchange rates with many families
- **Option A is already in place.** `User#manages_instance_settings?` lets only the super admin manage manual rates once a second real family exists (a single family's admin could manage them only while it was alone). Nothing to build; a test should pin this for the multi-family case.
- **Option B:** captures already store an operation's `rate` on the transaction (`Transaction#exchange_rate`, written by `Capture::Recorder`). What's left is task A2: reports and balances use that per-transaction rate where it's set, and the app lets the user set or edit it.

## Phases
1. **Open-signup readiness:** the multi-family rates test, the daily quota, family API keys.
2. **Server:** parsed operations on create, the shared validator, the backup chain, recording the tier, the context endpoint.
3. **Phone, all devices:** tier 0 rules + history, the context cache, the outbox, fast timeouts and the circuit breaker.
4. **Tier 1:** Apple Foundation Models in the app and Siri intents, or Siri AI filling structured fields through `AppEntity` queries for accounts and categories.
5. **Option B:** A2, reports using the per-transaction rate.
6. **Tier 2, only if needed:** an own on-device model, if usage shows many users without tier 1 who are often offline or not served well by tier 0.

## Open questions
- The per-user request rate limit on `/api/v1/captures` (Rack::Attack), on top of the token quota, to stop scripted abuse.
- Turkmen quality: whether tier 0 keyword lists plus Gemini are good enough, or Turkmen sentences need examples in the prompt.

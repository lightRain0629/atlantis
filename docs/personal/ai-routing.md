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
| 2. Own small model | Phone | Downloaded (opt-in, Wi-Fi), enough RAM, not Low Power Mode, not thermally throttled | Spike only: `mobile/ios/AtlantisLocalLLM`, not wired in (see [Tier 2 spike](#tier-2-spike-2026-12-08)) |
| 3. Server LLM | Cloud | Phone can't parse, the result is low-confidence, or the sentence needs follow-up questions | Yes: `Capture::LlmParser` |
| 4. Queue | Phone | No network or no server | No |

- **Tier 0** uses amount + currency word + category keyword, plus "last time *coffee* went to Coffee / Cash (TMT)" from the family's own entries. Keyword lists in en, ru and tk.
- **Tier 1** uses guided generation (`@Generable`) into the Operation shape. Don't hard-code devices or languages; ask at runtime. Siri AI can also fill the tool intent's fields itself if accounts and categories are exposed as `AppEntity` queries.
- **Tier 2** is a ~3B model in 4-bit through llama.cpp, with grammar-constrained output. Debt kinds from it always go to the server as well (see the spike's findings).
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

## Tier 2 spike (2026-12-08)
A prototype in `mobile/ios/AtlantisLocalLLM` (a Swift package, not used by the app yet).

**What it is**
- **Runtime:** llama.cpp's official xcframework (release b13056, 14 MB in the app). It's a plain C API, so the Siri intent can call it from Swift with no Flutter involved.
  - It reads GGUF files, so it can reuse Ollama's models.
  - Its GBNF grammars force valid Operation JSON.
  - It builds with Xcode 27.3 beta.
  - MLX Swift would need MLX-format weights and big package downloads. MediaPipe's LLM API has no constrained output and only takes `.task` models. Neither was tried.
- **API:**
  - `CaptureModel(modelPath:options:)` loads the model.
  - `parse(text:context:)` takes the parse context from `GET /captures/context` and returns `operationsJSON`, ready for `POST /captures` with `parser: "device:local_model"`, plus `questions`.
- **Grammar:** the GBNF grammar is built from the context. Accounts and categories can only be the family's own **names**; the code maps them to ids. Every kind gets only the fields the server accepts for it.
- **Prompt:** the server's rules, adapted to names. Two fixes are made in code: "yesterday / вчера / düýn" fixes the date, and known people are matched despite case endings ("Batyrdan" → Batyr).
- **Prefix cache:** the system prompt and context are kept in the KV cache between parses. They can also be saved to disk (`prefixCacheDirectory`, about 140 MB for Llama 3.2 3B), keyed by the prompt tokens, so a fresh process skips the long prompt.

**Results on the Mac (M3 Pro)**
- Model: Llama 3.2 3B Instruct Q4_K_M (1.9 GB). This is the file behind Ollama's `qwen3.5:4b` tag here, which is a copy of `llama3.2`.
- Test set: 28 sentences in `Eval/cases.json`:
  - 13 base: the 8 from `.personal/capture_try.rb` plus 5 in ru/tk
  - 9 hard: multi-operation, yesterday, transfer, lend/collect/repay
  - 6 held out
- Scoring: "core" means kind, amount, currency and account are right; "full" also needs the category, person, rate and date.

| | GPU (Metal) | CPU only |
|---|---|---|
| Base 13 (en 7 / ru 3 / tk 3) | core 13/13, full 12/13 | the same |
| All 28 | core 23/28, full 22/28 | core 24/28, full 23/28 |
| By language, all 28 | en 12/14, ru 6/7, tk 5/7 (core) | |
| Load | 0.3 s (mmap; the first run ever compiles Metal shaders, about 7 s) | 0.2–0.3 s |
| First parse, cold prompt (~1,270 tokens) | 3.3 s (prefill ~640 tok/s) | 12.4 s (~140 tok/s) |
| First parse, prefix loaded from disk | – | 4.7 s |
| Next parses | 1.7 s (~38 tok/s, ~60 tokens per operation) | 5.1 s (~14.5 tok/s) |
| Memory (`phys_footprint`) | 0.6–0.7 GB | 0.6–0.8 GB |

- Weights are mmapped, so they don't count in the footprint. **Weight repacking must stay off** (`use_extra_bufts = false`):
  - The official build has no I8MM, so repacked Q4_K runs scalar code, about 30× slower on the CPU.
  - Repacking also copies 1.9 GB into dirty memory.
- **CPU-only means no Metal at all.** Pass an empty device list and turn off KQV and op offload. With `n_gpu_layers = 0` alone, the KV cache stays on the GPU, which is slow.
- **Every miss was a debt kind:**
  - lend ↔ borrow and collect ↔ repay mixed up
  - the Turkmen "karz berdim" / "gaýtardym"
  - unknown names kept their case ending ("Arslana")
- Spelling the debt verbs out in the prompt made a 3B model worse elsewhere, so that was reverted.
- The server's `Capture::AutoSavePolicy` already never auto-saves debts. Even so, a tier 2 debt operation should go to tier 3, or at least be shown as a draft.

**iPhone and Siri constraints**
- **No GPU in the background.** An iPhone app in the background can't submit Metal work. Apple DTS says background GPU access (`BGContinuedProcessingTask`) is iPad-only.
  - Siri runs `LogMoneyIntent` in the app's own process, launched in the background, so the intent must use the CPU path. In the foreground the app can use the GPU.
  - So the Siri timing is the CPU column, plus the disk prefix cache.
- **Memory:** about 0.7 GB footprint is far below the iPhone limit, which is a few GB, and about 6 GB with `com.apple.developer.kernel.increased-memory-limit`, as others report.
  - The entitlement is optional for a 3B Q4 model with mmap. The lab app sets it to measure the difference.
  - An App Intents *extension* would have a much lower limit; the intent lives in the app, so this doesn't apply.
- **Size:** 1.9 GB for the 3B model, 1.3 GB for Qwen3.5-2B. Don't bundle it. Download it on demand (Wi-Fi, opt-in), as background assets or from our own server, into Application Support, excluded from backup.
  - Only offer it when `ProcessInfo.physicalMemory` ≥ 6 GB.

**Lab app (iPhone)**
- `LabApp/LLMLab.xcodeproj` (bundle id `dev.umyt.atlantis.llmlab`, generated by `generate_project.rb`) runs the same cases on the phone and has a "Parse with the local model" App Shortcut that logs what it saw inside an intent. To run it:
  ```bash
  cd mobile/ios/AtlantisLocalLLM/LabApp && export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
  xcodebuild -project LLMLab.xcodeproj -scheme LLMLab -configuration Release -destination generic/platform=iOS -derivedDataPath build -allowProvisioningUpdates build
  xcrun devicectl device install app --device <udid> "build/Build/Products/Release-iphoneos/LLM Lab.app"
  xcrun devicectl device copy to --device <udid> --domain-type appDataContainer --domain-identifier dev.umyt.atlantis.llmlab --source <model.gguf> --destination Documents/model.gguf
  xcrun devicectl device copy to ... --source <context.json> --destination Documents/context.json
  xcrun devicectl device process launch --device <udid> dev.umyt.atlantis.llmlab --run-eval    # phone unlocked
  xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier dev.umyt.atlantis.llmlab --source Documents/results-gpu.jsonl --destination .
  python3 ../Eval/score.py <context.json> results-gpu.jsonl
  ```
- On the Mac: `Eval/run_mac.sh <model.gguf> <context.json>` runs GPU, CPU cold and CPU with the disk prefix.

**Next, if tier 2 goes ahead**
1. Measure on the phone (see the PR).
2. Try Qwen3.5-2B and Gemma 4 E2B. They couldn't be downloaded here at ~60 KB/s.
3. Speed up generation by decoding grammar-forced tokens (JSON keys) in one batch.
4. Add a `MethodChannel` (`atlantis/local_llm`: `status`, `download`, `parse`) over the same Swift class for Flutter.
5. In the ladder, use tier 2 only when tier 0 and tier 1 can't, and send its debt kinds and anything below 0.85 to tier 3 when online.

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
| 6 | Tier 2: own on-device model, only if usage shows the need | Spike done on the Mac (llama.cpp + Llama 3.2 3B); not wired in |

## Open questions
- A per-user request rate limit on `/api/v1/captures` (Rack::Attack), on top of the token quota, to stop scripted abuse.
- Turkmen quality: whether tier 0 keyword lists plus Gemini are good enough, or Turkmen sentences need examples in the prompt.
- Whether device tiers should have their confidence capped until they're proven, so they don't auto-save on their own say-so.

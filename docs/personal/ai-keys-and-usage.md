# AI keys, the daily quota and usage

How a family's AI calls are paid for: the free daily allowance on the instance's key, the family's own key, and the usage views. Capture-specific behaviour is in `capture-api.md`.

## Daily quota (platform key)
- `Ai::Quota`: a family may spend `Setting.ai_daily_free_tokens` (default 60,000) tokens a day on the instance's key. Days start at midnight in `families.timezone`, or UTC when that's unset. It counts `llm_usages.total_tokens`, failed requests included, except rows marked `metadata["key"] = "family"`. A family with a super admin isn't limited.
- Once the allowance is spent, `Ai::Router` returns `:quota_exceeded` for every feature that runs on the platform key. Chat checks the quota itself, because it doesn't go through the router. It's a soft limit: calls already running finish.
- `Ai::Quota.for(family)` is cached per request or job (`Current.ai_quotas`). A new usage row clears the cache, and so does the next day.

## The family's own key (`FamilyAiKey`)
- **One key per family**, Gemini or OpenAI. The base URL comes from the provider and can't be set. The key is stored encrypted and shown only by its last 4 characters. Family admins manage it in Settings → AI key and at `/api/v1/family_ai_key`.
- **Saving.** The key is checked with a tiny chat call before it's saved (`FamilyAiKey#verify_and_save`). That call runs outside any database transaction. If a second key is saved for the family at the same moment, it fails with "already has a key", not a 500. Changing the provider without naming a model takes the new provider's default. A bad Gemini key comes back as HTTP 400 "API key not valid"; it's shown as refused, like a 401.
- **Features** (`family_ai_keys.features`): `parse_capture chat categorize detect_merchants enhance_merchants bill_setup extract_pdf`. That's every LLM feature an OpenAI-compatible endpoint can serve, and all of them are on by default. Existing keys got all of them through the migration.
  - `enhance_merchants` always follows `detect_merchants`, because they share a consent row. Settings shows one "Merchants" switch for both.
  - Embeddings, the vector store and document search stay on the platform.
  - The key doesn't serve categorization for a family that chose Jev, or chat for a family that uses an external assistant.
  - Admins change the features in Settings without entering the key again, or with `PUT /api/v1/family_ai_key` and no `api_key`.
- **Routing.** For a feature the key serves, `Ai::Router#resolve` returns a plan whose only route is the key (`FamilyAiKey#config_model`: structured output, tools, streaming, vision).
  - The platform's configuration and quota don't apply; the person's or family's consent does. So `Ai.available?` and `Ai.plan` work for the family even when the instance has no AI configured.
  - `Ai.plan(...).model.name` is the key's model.
- **Providers.** Every call site asks `FamilyAiKey.provider_for(family, feature)` first and keeps its platform provider otherwise. The call sites:
  - `Assistant::Builtin` (chat)
  - `Family#resolved_categorization_provider`
  - `Family::AutoMerchantDetector`
  - `ProviderMerchant::Enhancer`
  - `RecurringTransaction::AiSetupSuggester`
  - `Assistant::Function::ImportBankStatement` and `PdfImport::AiProcessor`
  - `Capture::LlmProviderChain`
- **`FamilyAiKey::LlmProvider`** wraps every call on the key:
  - It always uses the key's model, whatever model the caller names.
  - It sends none of the instance's `OPENAI_EXTRA_HEADERS`, and ignores the instance's `OPENAI_SUPPORTS_RESPONSES_ENDPOINT`.
  - It sets `Current.family_ai_key_call` while the call runs.
- **Usage tagging.** `LlmUsage` marks every row created while that flag is set with `metadata["key"] = "family"`, whichever recorder writes it: the per-provider usage recorders, the chat recorder, or `Ai::Instrumentation::UsageSubscriber`. This is the only mechanism. Callers pass no metadata.
- **Chat model rule.** While the key serves chat, every reply uses the key's provider and model, including replies in chats started on a platform model. The reply's `ai_model` records the key's model.
  - New messages default to the key's model (`Chat.default_model(family)`).
  - When the key is removed or chat is switched off, the next reply goes back to the platform model the message names.
  - The chat history budget (`Assistant::TokenBudget`) stays the instance's setting.
- **Failure.** A failure of the key itself comes back as `FamilyAiKey::FailedError`, and a `family_ai_key` `DebugLogEntry` is written. Those failures are unauthorized (a Gemini 400 bad key included), no credit, rate limited, model missing, unreachable, timeout and a 5xx.
  - The error asks the person to fix the key or remove it.
  - Nothing retries on the platform key. Chat shows the message, categorization raises it, merchant detection logs it, and capture parsing fails with `family_ai_key_failed`.
  - Other failures (an unusable answer, input too long) are ordinary failures, as on the platform.

## Usage (`Ai::UsageSummary`)
- **platform**: `limited`, `used`, `limit`, `remaining`, `resets_at`, and today's usage by `llm_usages.operation`.
- **family_key** (`null` without a key): `provider`, `model` and `features`, plus tokens, requests and estimated cost (USD, where usage rows have a price) for today and for the last 30 days, today included. Both are broken down by operation.
- **Where it's shown:**
  - Settings → AI key (admins): the free allowance and the key's usage side by side. Without a key, only the allowance, with a hint that a key lifts the limit for the features chosen.
  - The chat page: one read-only line for everyone with AI on, with the free tokens left today and the key's tokens today. It's hidden for an unlimited family without a key. Members can't open the admin-only AI settings, so the chat page is where they see AI.
  - `GET /api/v1/ai_usage`: any family member, `read` scope, for the app.

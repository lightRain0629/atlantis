# Atlantis branding

The app shows the Atlantis mark instead of the Sure logo, on the web and in the mobile app.

![Icons and marks](images/atlantis-branding.png)

## Where it lives
- **Master mark:** `app/assets/images/atlantis-mark.svg` (black) and `atlantis-mark-white.svg` (white), transparent. The filled "A" was traced from the original Atlantis logo.
- **Web:**
  - `shared/_brand_mark` shows the black mark on the light theme and the white one on the dark theme (`theme-dark:`).
  - Favicons, PWA and home screen icons are in `public/`. Favicons use a black tile so they show on any tab bar.
  - Icon geometry notes are in `app/views/pwa/manifest.json.erb`.
- **Name:** set `PRODUCT_NAME=Atlantis` in the environment. See [The product name](#the-product-name).
- **Mobile:**
  - `mobile/assets/icon/`: light icon (white background, black A), dark icon (black background, white A), tinted icon, and the Android adaptive foreground.
  - `mobile/assets/images/logomark.svg` is the mark in `currentColor`; `SureLogo` tints it with the primary text color.
  - The app title is "Atlantis" (en, ru, and the Android label).

## The product name
The web app reads its name from `PRODUCT_NAME` (default "Sure") through `Rails.configuration.x.product_name` (`config/initializers/brand.rb`); views use the `product_name` helper. Production sets `PRODUCT_NAME=Atlantis`.

**Translations.** Upstream's locale files say "Sure" in about 140 en and 100 ru strings. Rather than edit them (and fight every monthly merge), a filter rewrites them as they load:
- `lib/brand/i18n_product_name.rb` (`Brand::I18nProductName`), prepended to `I18n::Backend::Simple` by `config/initializers/brand_i18n.rb`.
- It works in `store_translations`, so each string is rewritten once when the locale files load (about 40 ms at boot) and lookups cost nothing extra. Interpolated values (a merchant called "Sure Bank") are never touched.
- Only the whole, capitalised word changes: "make sure", "ensure" and "SureFinance" stay. Text inside `%{...}`/`%<...>` placeholders and HTML tags stays.
- "a Sure account" becomes "an Atlantis account" when the name starts with a vowel.
- With `PRODUCT_NAME` unset or "Sure", nothing changes, so upstream tests run as before.
- The test `test/lib/brand/i18n_product_name_test.rb` loads every en and ru file and fails if a string outside the exclusions still says "Sure".

**Exclusions** (`EXCLUDED_KEYS`; a key covers everything under it). These name upstream's project, hosted service or file format, not this app:
| Keys | Why |
|---|---|
| `onboardings.trial` | The 45-day trial on upstream's hosted service ("on our AWS"). Only shown in managed mode. |
| `subscriptions` | Billing and "Contribute and support Sure" for upstream's hosted service. Managed mode only. |
| `sure_import`, `imports.new.import_sure`, `imports.type_labels.sure_import`, `imports.table.row.type_labels.sure_import`, `imports.ready.missing_merchant_warning_description` | "Sure" here is the NDJSON export format (and its history), which any Sure-based app writes. "Import from Atlantis" would also be confused with the planned import from the old Atlantis app. |

**Hardcoded text** uses `product_name`: the OAuth/MCP sign-in heading (`layouts/doorkeeper/application`), the support-access bar (`impersonation_sessions/_approval_bar`: support access is granted to this deployment's super admins, so "Atlantis support staff" is accurate), and the passkey relying-party name (`WebauthnRelyingParty`; only the display name, so existing passkeys keep working).

**Left as "Sure" on purpose:**
- The TOTP issuer "Sure Finances" (`User#provisioning_uri`). Authenticator apps store it with the secret; changing it would leave existing entries mislabelled or duplicated.
- Code and identifiers: `Sure.version`, `SureTheme`, the `sureapp://` scheme, the "Sure Mobile" OAuth app name (looked up by name), provider User-Agent headers, Plaid's `client_name`.
- The chat assistant's default prompt ("called Sure"). A family can change it at `/settings/ai_prompts`.
- The service worker's fallback notification title; the server always sends `product_name` as the title.

**Mobile.** The app's name is fixed, so its strings say "Atlantis" directly: `app_en.arb`, the intro screens, the biometric prompt and the iOS local-network usage text. Run `fvm flutter gen-l10n` after changing the ARB files.

## Contact, feedback and the changelog
Links that used to send people to the Sure community (its Discord, GitHub issues and releases) point at Atlantis instead.
- **Settings:** `config/initializers/contact.rb` reads `SUPPORT_EMAIL` (default `n.umyt@proton.me`), `SUPPORT_TELEGRAM` (default `UmytN`) and `SOURCE_URL` (default this repo). An empty value hides the links that use it. `ContactHelper` builds the links.
- **Web:**
  - The sidebar help button and "Contact" in the user menu open Telegram, or the email when Telegram is unset.
  - The Feedback page opens an email with a subject for feature requests and bug reports, and has a Telegram card.
  - In the user menu, the version opens the changelog and the commit opens `SOURCE_URL`.
- **Changelog:** `/changelog` ("What's new" in Settings) shows `docs/personal/changelog/<locale>.md` (en and ru), falling back to en. It shows upstream's GitHub releases only when there's no file. **Add an entry there for every user-facing change**, in plain language and in both languages. The "What's new" popup after a deploy still looks for upstream release tags, so it stays hidden.
- **Mobile:** "Contact us" opens Telegram (`mobile/lib/constants/contact.dart`), and the default and example server URL is `https://money.umyt.dev`.
- **Guide:** Settings → Guides renders upstream's `docs/onboarding/guide.md` with the product name (through `Brand::I18nProductName.rebrand`) and without its "report problems to the Sure community" note (`Settings::GuidesController`). The file itself is unchanged.
- **Android package id:** `dev.umyt.atlantis`, the same as the iOS bundle id. It used to be upstream's `am.sure.mobile`, so "Check for update" could find upstream's Play Store app. A phone with the old build needs to uninstall it once, because Android treats the new id as a different app.
- **Still upstream:** the admin-only links to upstream's hosting docs (Redis error page, encryption guide), and the unused store-upload workflows in `.github/workflows/`.

## Credit and source (AGPL-3.0)
Atlantis is based on Sure, which is AGPL-3.0, so people using the hosted app must be able to get its source. The web footer no longer says "community fork of Maybe Finance". It shows "© <year> Atlantis" and the line "Based on Sure, licensed under AGPL-3.0 • Source code" (`layouts/shared/_source_credit`). The same line is under the version in the user menu. "Source code" opens `SOURCE_URL` and is hidden when that setting is empty; the credit stays. `LICENSE` and the upstream attribution in `README.md` are unchanged.

## Regenerating the mobile icons
After changing the PNGs in `mobile/assets/icon/`:
```bash
cd mobile && fvm dart run flutter_launcher_icons
git checkout -- ios/Runner.xcodeproj/project.pbxproj   # the tool rewrites an unrelated build flag
```

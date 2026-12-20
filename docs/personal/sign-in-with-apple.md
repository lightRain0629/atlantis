# Sign in with Apple

People can sign in with their Apple Account on the web and in the mobile app (the app opens the same flow in the browser), and an invited person can sign up with it from the invitation link (see "Signing up with Google or Apple" below). It works like Google sign-in: with `AUTH_JIT_MODE=link_only` (production), an Apple login links to an existing account after a password check, or creates an account only for an email with a pending invitation.

## Apple Developer setup (team `RYNL54USUS`)
- **App ID** `dev.umyt.atlantis`: the Sign In with Apple capability is on, as a primary App ID.
- **Services ID** `dev.umyt.atlantis.web`: Sign In with Apple is on, configured with:
  - domain `money.umyt.dev`
  - return URL `https://money.umyt.dev/auth/apple/callback`
- **Key** `DA77F8V789` (Sign in with Apple, for `dev.umyt.atlantis`): the `.p8` file is in `.personal/apple/`. Apple lets you download it only once.

## Server settings
All four must be set, or Apple isn't registered and its button doesn't show:

| Variable | Value |
|---|---|
| `APPLE_SIGN_IN_SERVICES_ID` | `dev.umyt.atlantis.web` |
| `APPLE_SIGN_IN_TEAM_ID` | `RYNL54USUS` |
| `APPLE_SIGN_IN_KEY_ID` | `DA77F8V789` |
| `APPLE_SIGN_IN_PRIVATE_KEY` | The `.p8` contents on one line, newlines written as `\n` |

## How it works
- **Wiring:** `config/initializers/omniauth_apple.rb` loads `lib/apple_sign_in/` once, outside the autoloader. It registers `AppleSignIn::Strategy` as the provider `apple` in a second `OmniAuth::Builder`, and adds it to `Rails.configuration.x.auth.sso_providers`. Upstream's provider registry and `auth.yml` are untouched.
- **Strategy** (`lib/apple_sign_in/strategy.rb`):
  - It's an OAuth2 strategy. The client secret is a fresh ES256 JWT for every token exchange (`AppleSignIn.client_secret`), so nothing needs renewing every 6 months.
  - The user comes from the ID token. `AppleSignIn.verify_id_token` checks the signature against Apple's published keys (cached for an hour, refetched on an unknown `kid`), the issuer, the audience (the Services ID), the expiry, and a single-use nonce kept in the session.
  - Apple sends the name only on the first sign-in, as a `user` form field.
- **Cross-site POST** (`lib/apple_sign_in/form_post_bridge.rb`):
  - Apple returns with a cross-site POST (`response_mode=form_post`, which it requires for the name and email scopes). The browser doesn't send our `SameSite=Lax` session cookie with it, so OmniAuth would lose its state and nonce.
  - The bridge, placed before OmniAuth, answers that POST with a 303 to the same URL as a GET. A top-level GET carries the cookie, and OmniAuth finishes the sign-in there.
- **Labels:** `sessions.new.apple` (en, ru) on the login page and in `/api/v1/auth/sso_providers`.

## Known limits
- **Hide My Email:** if someone chooses it, Apple gives a private relay address. Signing up from the invitation link still works. The "Sign up with Apple" button on the sign-up page carries the invitation, so the account is created for it under the invited email. Signing in from the plain sign-in page with a relay address can only link to an existing account.
- **Email to relay addresses:** to deliver to relay addresses, register `money.umyt.dev` and the sender `noreply@money.umyt.dev` under Apple Developer → Services → Sign in with Apple for Email Communication.
- **Provider source:** the provider list comes from boot-time config. With `AUTH_PROVIDERS_SOURCE=db` (providers managed in the admin UI), Apple isn't listed. Production uses the default (YAML).
- **No native iOS sheet yet:** the iOS app uses the browser flow. The native sheet (`ASAuthorizationAppleIDProvider`) would need a server endpoint that checks an ID token issued for the bundle ID `dev.umyt.atlantis`.

## Signing up with Google or Apple
The invitation link's first page (`invitations/accept_choice`) and the sign-up page (`registrations/_sso_sign_up`, `SsoSignUpHelper`) show "Sign up with Google" and "Sign up with Apple" when it was opened from an invitation. It also shows them when just-in-time creation is open, which production never is.
- **The token travels with the sign-in:** with an invitation, each button posts to `/auth/<provider>?invitation=<token>`. OmniAuth hands the token back at the callback (`omniauth.params`), and `SessionsController#pending_oidc_auth` keeps it with the pending sign-in.
- **The account joins that invitation:** `SsoInvitation#sso_invitation_for` finds the invitation by that token first, and by the provider's email otherwise. An invitation found by token sets the new account's email to the invited one, because the provider's email can differ or be a relay address. The account joins the invitation's family and role, and the invitation is marked accepted.
- **Without a valid pending invitation,** link-only mode still refuses to create an account.

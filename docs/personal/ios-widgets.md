# iOS widgets (personal fork)

Atlantis has a widget extension (`mobile/ios/AtlantisWidgets`, bundle `dev.umyt.atlantis.AtlantisWidgets`, iOS 18+) with three widgets:

- **Log money** (home screen small; lock screen circular, rectangular and inline): opens `sureapp://capture`, the app's quick capture screen, where the person types or dictates in their own words. A widget can't take text input itself.
- **Quick log** (small: 2 presets, medium: 4, large: 8): the most frequent entries from `GET /api/v1/captures/context` `history`, each with its latest amount. Tapping one sends it as a phone-parsed capture (`parser: "device:rules"`, `source: "shortcut"`, `confidence: 1.0`) and confirms it if it came back as a draft, because the tap is the confirmation. The result ("Saved: Expense 25 TMT · Coffee…" or the error) shows on the widget for 5 minutes. The last presets are cached in the app group, so they stay visible while the server can't be reached. The timeline refreshes every 30 minutes and after each tap.
- **Log money control** (Control Center, Lock Screen, Action button): opens quick capture.

## Session sharing
The widgets can't read the Flutter app's Keychain items. Each time the app becomes active, `WidgetSessionSync` copies the server URL and auth header (`CaptureClient.savedCredentials()`) into a keychain item in the app group `group.dev.umyt.atlantis` (`AtlantisSession`, readable after the first unlock), and reloads the widgets when it changed. Signing out removes it. Until the app has been opened once after installing, the widgets ask to open Atlantis and sign in.

## Limits
- Widget strings are English only for now, like the Siri intents.
- A preset always uses its latest amount; there's no way to change the amount from the widget.
- An OAuth access token lasts 30 days and is refreshed only when the app is opened.

# Atlantis branding

The app shows the Atlantis mark instead of the Sure logo, on the web and in the mobile app.

![Icons and marks](images/atlantis-branding.png)

## Where it lives
- **Master mark:** `app/assets/images/atlantis-mark.svg` (black) and `atlantis-mark-white.svg` (white), transparent. The filled "A" was traced from the original Atlantis logo.
- **Web:**
  - `shared/_brand_mark` shows the black mark on the light theme and the white one on the dark theme (`theme-dark:`).
  - Favicons, PWA and home screen icons are in `public/`. Favicons use a black tile so they show on any tab bar.
  - Icon geometry notes are in `app/views/pwa/manifest.json.erb`.
- **Name:** set `PRODUCT_NAME=Atlantis` in the environment (`config/initializers/brand.rb`). It sets the page title, the PWA name and the footer.
- **Mobile:**
  - `mobile/assets/icon/`: light icon (white background, black A), dark icon (black background, white A), tinted icon, and the Android adaptive foreground.
  - `mobile/assets/images/logomark.svg` is the mark in `currentColor`; `SureLogo` tints it with the primary text color.
  - The app title is "Atlantis" (en, ru, and the Android label).

## Regenerating the mobile icons
After changing the PNGs in `mobile/assets/icon/`:
```bash
cd mobile && fvm dart run flutter_launcher_icons
git checkout -- ios/Runner.xcodeproj/project.pbxproj   # the tool rewrites an unrelated build flag
```

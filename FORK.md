# Personal fork rules

This repo is **lightRain0629/atlantis**, a personal fork of [we-promise/sure](https://github.com/we-promise/sure) (AGPL-3.0) used by one family. Upstream is merged in about once a month, and dependency updates arrive with it: Dependabot version updates are off (keep `.github/dependabot.yml` deleted), and CI's `scan_ruby` flags vulnerable gems in between.

## Nothing goes to upstream by accident
- Push only to `origin` (lightRain0629/atlantis). Never push to `upstream`; its push URL is disabled on purpose.
- Open PRs **only against this fork**: `gh pr create --repo lightRain0629/atlantis --base main`. Never open issues, PRs, comments or reviews on `we-promise/sure`. Offering something upstream is a manual decision the owner makes.
- In commits, PR text and code comments, don't write cross-repo references such as `we-promise/sure#123` or links to upstream issues and PRs, because GitHub posts a backlink on the upstream thread. Describe the upstream change in words instead.

## Working in this fork
- Read `AGENTS.md` (upstream conventions) and follow it.
- Personal features live in new, namespaced files where possible (`app/models/capture*`, `app/models/counterparty*`, `app/controllers/api/v1/captures_controller.rb`, …). Keep edits to upstream files small, so the monthly merge stays easy. Don't reformat code you aren't changing.
- Specs for personal features are in `docs/personal/` (start with `docs/personal/capture-api.md`). If you change one, update the doc in the same PR.
- User-facing strings go through i18n, in `en` (required) and `ru`.
- Add tests. Before opening a PR, run the tests for the areas you touched (`bin/rails test <paths>`), `bin/rubocop`, and `npm run lint` if JS changed.
- Never commit secrets. `.env.local` stays local.

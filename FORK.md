# Personal fork rules

This repo is **lightRain0629/sure**, a private copy of [we-promise/sure](https://github.com/we-promise/sure) (AGPL-3.0) for Atlantis. It's no longer a GitHub fork: upstream is the `upstream` git remote, merged in about once a month with `git fetch upstream` and a normal merge PR. GitHub Actions and Dependabot version updates are off here; dependency bumps come with the upstream merge (keep `.github/dependabot.yml` deleted).

AGPL-3.0: if Atlantis is offered to other people as a service, they must be able to get the source of the running version, even though this repo is private.

## Nothing goes to upstream by accident
- Push only to `origin` (lightRain0629/sure). Never push to `upstream`; its push URL is disabled on purpose.
- Open PRs **only against this repo**: `gh pr create --repo lightRain0629/sure --base main`. Never open issues, PRs, comments or reviews on `we-promise/sure`. Offering something upstream is a manual decision the owner makes.
- In commits, PR text and code comments, don't write cross-repo references such as `we-promise/sure#123` or links to upstream issues and PRs, because GitHub posts a backlink on the upstream thread. Describe the upstream change in words instead.

## Working in this fork
- Read `AGENTS.md` (upstream conventions) and follow it.
- Personal features live in new, namespaced files where possible (`app/models/capture*`, `app/models/counterparty*`, `app/controllers/api/v1/captures_controller.rb`, …). Keep edits to upstream files small, so the monthly merge stays easy. Don't reformat code you aren't changing.
- Specs for personal features are in `docs/personal/` (start with `docs/personal/capture-api.md`). If you change one, update the doc in the same PR.
- User-facing strings go through i18n, in `en` (required) and `ru`.
- Add tests. Before opening a PR, run the tests for the areas you touched (`bin/rails test <paths>`), `bin/rubocop`, and `npm run lint` if JS changed.
- Never commit secrets. `.env.local` stays local.

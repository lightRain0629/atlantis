# Claude Code cloud sessions

How cloud sessions on `lightRain0629/sure` get a working Rails environment, and what keeps their work inside this fork.

## Environment setup script (claude.ai/code → environment settings)
Paste this into the environment's **setup script**. It's cached per environment, so the slow Ruby compile happens once:

```bash
#!/bin/bash
set -e
RUBY_VERSION=3.4.13
export RBENV_ROOT="${RBENV_ROOT:-$HOME/.rbenv}"
if [ ! -d "$RBENV_ROOT/versions/$RUBY_VERSION" ]; then
  rm -rf /tmp/ruby-build
  git clone -q --depth 1 https://github.com/rbenv/ruby-build.git /tmp/ruby-build
  /tmp/ruby-build/bin/ruby-build "$RUBY_VERSION" "$RBENV_ROOT/versions/$RUBY_VERSION"
fi
apt-get update -qq && apt-get install -y -qq --no-install-recommends libvips libpq-dev postgresql-client
```

Keep network access on **Limited** with "Allow package managers" turned on, and add **`cache.ruby-lang.org`** to the allowed hosts. "Allow package managers" covers rubygems, npm, apt and `git clone` from github.com, but not the Ruby source tarball. Without that host, ruby-build fails with `Could not resolve host: cache.ruby-lang.org` (setup script) or `curl: (22) ... 403` (SessionStart hook), and nothing after it runs. Update `RUBY_VERSION` when `.ruby-version` changes after an upstream merge.

The image already ships rbenv with `RBENV_ROOT=/opt/rbenv`, so Ruby lands in `/opt/rbenv/versions/<version>`. Postgres 16 and Redis are preinstalled. The Redis init script prints a harmless `ulimit: error setting limit` warning.

## SessionStart hook (in the repo)
`.claude/settings.json` runs `bin/cloud-session-start` at the start of every session. It exits straight away unless `CLAUDE_CODE_REMOTE=true`, so it never touches a developer machine. In the cloud it:
1. installs Ruby from `.ruby-version` if the setup script hasn't
2. starts Postgres 16 and Redis, which are preinstalled but not running
3. writes the gitignored `.env.local` / `.env.test.local` (DB_HOST, POSTGRES_USER/PASSWORD, REDIS_URL)
4. runs `bundle install`, `npm install` and the token build, then `db:prepare` for development and test

Then `bin/rails test <paths>` works.

## Keeping work inside the fork
- **The GitHub App boundary (the hard limit):** cloud sessions can open PRs only on repos where the Claude GitHub App is installed. Install it on `lightRain0629/sure` only, never on `we-promise`. The repo was recreated as a private standalone repo on 2026-12-08, so the app installation must list the new repo (same name, new id).
- **Deny rules** in `.claude/settings.json`: no `git push upstream`, no `gh … --repo/-R we-promise…`, no `gh api` calls to upstream pulls or issues. These rules load only in **single-repository** cloud sessions, so start fork sessions with this repo alone.
- **Instructions:** `FORK.md` (imported from `CLAUDE.md`) tells every session to open PRs with `gh pr create --repo lightRain0629/sure --base main` and never to write cross-repo references.
- **Locally:** the `upstream` remote's push URL is disabled, and `gh repo set-default` points at the fork.

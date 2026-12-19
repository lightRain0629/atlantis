# CI/CD (GitHub Actions)

The repo is public, so GitHub's standard runners cost nothing. Three workflows run:

| Workflow | When | What |
|---|---|---|
| `pr.yml` → `ci.yml` (upstream) | Every pull request that touches the Rails app | Brakeman, bundler-audit, importmap audit, Rubocop, ERB lint, Biome, unit tests (sharded), API docs, system tests |
| `atlantis-mobile.yml` | Pull requests and pushes to `main` that touch `mobile/`; manual runs | `flutter analyze` and `flutter test`. Then, on `main` and manual runs only, a signed release APK as a build artifact; a manual run with **release** ticked also publishes it as a GitHub release |
| `atlantis-deploy.yml` | Every push to `main`, except changes only in `mobile/`, `desktop/` or `charts/`; manual runs | Builds the app image, pushes it to GHCR (`ghcr.io/lightrain0629/atlantis:<sha>`), and deploys it to money.umyt.dev |

Upstream's other workflows (Docker publishing, Helm, Play Store, TestFlight, desktop, LLM evals and pricing, the Maybe sync, docs updates, pipelock, and upstream's mobile CI, which pins an older Flutter) are **disabled in the repo settings**, not deleted. Their files stay as they are for the monthly upstream merge. A new upstream workflow starts out enabled, so check `gh workflow list --all` after each merge and disable what doesn't apply.

## Deploy
1. The `build` job writes `.sure-version` (`0.0.0-dev.<first 9 of the sha>`). Without it the backup sidecar refuses to run. It also leaves `mobile/`, `desktop/` and `charts/` out of the build context, then builds the root `Dockerfile` with a GitHub Actions layer cache.
2. The `deploy` job runs in the **production** environment, which only `main` can use. It connects to atlantis-1 as root with a key that may run nothing but `/opt/sure/ci-deploy.sh` (`command="…",restrict` in `authorized_keys`). It sends `deploy <sha>` and puts the job's own short-lived `GITHUB_TOKEN` on stdin; the script uses that token only to pull the image.
3. `ci-deploy.sh`:
   1. Pulls the image and tags it `sure-atlantis:<short sha>` and `sure-atlantis:0.0.0-dev.<short sha>`. Backup manifests name the second tag.
   2. Sets `SURE_IMAGE_TAG` in `.compose.env` and runs `docker compose up -d`. Migrations run when web boots.
   3. Removes every app image except this release and the previous one.
   4. Logs to `/var/log/atlantis-ci-deploy.log`.
4. The job then waits up to 10 minutes for `https://money.umyt.dev/up`.

Deploys run one at a time, in order. A local copy of the script is in `.personal/atlantis-1-deploy/`.

**Rollback:** set `SURE_IMAGE_TAG` in `/opt/sure/.compose.env` to the previous short sha, which is still on the server, and run `docker compose --env-file .compose.env up -d`. A rollback across a migration needs a database restore (`docker compose --env-file .compose.env run --rm backup restore`).

**Manual deploy** still works as before: upload a `git archive` to `/opt/sure/src` and run `./deploy.sh <sha>`, which builds on the server.

**Secrets** (environment `production`): `DEPLOY_SSH_KEY` (the private key; no other copy is kept), `DEPLOY_HOST`, `DEPLOY_KNOWN_HOSTS`. To rotate the key:
1. Generate a new ed25519 key.
2. Replace the `github-actions-deploy@atlantis` line in atlantis-1's `/root/.ssh/authorized_keys`, keeping the `command="/opt/sure/ci-deploy.sh",restrict` prefix.
3. Run `gh secret set DEPLOY_SSH_KEY --env production`.

## Android APK
- The pinned Flutter version comes from `mobile/.fvmrc`.
- The release key is decoded into the runner's temp directory for the build and removed afterwards. Secrets (environment `android-release`, `main` only): `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_PASSWORD`, `ANDROID_KEY_ALIAS`. The originals are in `.personal/android/`.
- **Version:** the build name is the date (`2026.12.20`) and the version code is `100 + run number`.
  - Mac builds use version code 1, so a CI build installs over them.
  - A CI build can't be installed over a newer one; uninstall first, or build a newer one.
- **Where to get it:**
  - The workflow run's artifact (`Atlantis-<date>-<sha>.apk`, kept 30 days). Downloading an artifact needs a GitHub login.
  - With **release** ticked on a manual run: a GitHub release named `android-<date>-<run>`, which anyone can download.
- The iOS app still builds on the Mac (see the handoff notes). A TestFlight upload needs an App Store Connect key and isn't set up.

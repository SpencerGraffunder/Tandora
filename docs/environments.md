# Environments: staging (`master`) vs production (releases)

Tandora runs in two environments on two hostnames. The rule that separates them
is the **artifact**, not a config flag:

| | Staging / dev | Production / release |
|---|---|---|
| Web client | <https://tandora-dev.nuclearquads.com> | <https://tandora.nuclearquads.com> |
| Game server | `wss://tandora-dev.nuclearquads.com/ws` | `wss://tandoraserver.nuclearquads.com` |
| Built from | every push to the default branch (`master`) | a published GitHub **Release** only |
| GitHub artifact | rolling **prerelease** tagged `dev` | versioned release, e.g. `v1.2.3` |
| CI workflow | `.github/workflows/build.yml` | `.github/workflows/release.yml` |
| Hosted on | Unraid **UnCube**, docker compose `tandora-dev` (game server + nginx) | Unraid **UnCube** container `tandora-server` (:7777) + GitHub Pages (`tandoraweb`) |
| Deployed by | `/mnt/user/appdata/tandora-dev/update-tandora-dev.sh` polling `releases/dev` | `/mnt/user/appdata/tandora/update-tandora.sh` polling `releases/latest` |
| Client build | export presets **`Web (dev)` / `Linux (dev)`** (`custom_features="dev"`) | presets `Web` / `Linux` (no custom features) |

A push to `master` can never reach production: the `dev` artifact is a
**prerelease**, and GitHub's `/releases/latest` endpoint ignores prereleases.
A release can never be a surprise: nothing publishes one but a human.

The default branch is `master`; CI also accepts `refs/heads/main`, so renaming it
later is a GitHub settings change with no workflow edit required.

To exercise the deploy chain without merging (or to re-publish after a failed
deploy), run **Build Tandora (dev) → Run workflow** on any branch:
`workflow_dispatch` publishes the same `dev` prerelease. It still cannot touch
production, because it never writes to `latest`.

## How the client picks a server

`scripts/ServerAddress.gd::resolve()`, called from
`scripts/Network.gd::_set_server_address_and_protocol()`; first match wins
(unit-tested by `tests/test_server_address_selection.gd`):

1. `--server=wss://host[:port][/path]` on the command line (scheme optional), or
   the `TANDORA_SERVER_URL` environment variable — for tests and ad-hoc runs.
2. Feature tag `local` → `ws://127.0.0.1:7777` (see the Debugging Setup feature
   tags in `README.md`).
3. Feature tag `dev` → `wss://tandora-dev.nuclearquads.com/ws`.
4. Otherwise → `wss://tandoraserver.nuclearquads.com`.

The `dev` tag comes from the dev export presets, so a staging build can only
ever talk to staging — there is nothing to misconfigure at deploy time. CI
asserts this on every build by booting the exported server binary and grepping
its startup log for the expected address line.

The dev URL carries a `/ws` path because the dev stack's nginx serves the site
and proxies websockets on one hostname. Godot's WebSocket server ignores the
request path, so the same URL works for the web and the native clients.

## Cutting a release

```sh
git checkout main && git pull
gh release create v1.2.3 --generate-notes     # tag on main; CI does the rest
```

`release.yml` then builds the server + web export from that tag, verifies the
server binary points at the release host, uploads `tandora.x86_64` and
`tandora-web.tar.gz` to the release, and pushes the web build to GitHub Pages.
Within ~10 minutes the release server notices the new release id and redeploys
itself (idempotent, refuses to roll backwards, keeps the old binary as
`tandora.x86_64.bak`).

## Testing against staging instead of production

```sh
TARGET=dev bash tests/run_live_e2e.sh     # staging stack
bash tests/run_live_e2e.sh                # release server (default)
TANDORA_SERVER_URL=ws://127.0.0.1:7777 bash tests/run_live_e2e.sh
```

Prefer `TARGET=dev`: the release server is a public, player-facing box (see the
etiquette notes in `tests/live_e2e_client_a.gd` — one wrong-password attempt
per account, unique throwaway accounts, sessions revoked).

## Rolling back

* **Staging:** the dev box keeps the previous binary as `tandora.x86_64.bak`;
  or deploy any older artifact by hand (see `docs/accounts-baseline.md`,
  "Manual deploy / rollback"). Staging breakage never affects players.
* **Production:** publish a new release from the good commit (preferred), or
  restore `/mnt/user/appdata/tandora/tandora.x86_64.bak` and restart the
  `tandora-server` compose project — note the updater will re-install the newer
  release id on its next pass, so the fix has to land as a release too.

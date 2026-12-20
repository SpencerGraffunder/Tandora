# Tandora — Accounts Protocol

Account creation, login, logout, and session validation for the dedicated
server. Implemented in `scripts/AccountService.gd` (store + logic),
`scripts/PasswordHasher.gd` (KDF), `scripts/SecureRandom.gd` (random bytes),
and bridged over the WebSocket channel in `scripts/Network.gd`.

Verified live 2026-10-20 (see `tests/run_accounts_tests.sh`).

## Transport: one request/response RPC pair

"Endpoints" in this codebase are Godot multiplayer RPCs on the existing
WebSocket channel — there is no HTTP. One request RPC and one response RPC
cover all four account actions:

```
client -> server:  rpc_account_request(request_id, action, email, secret, username)
server -> client:  rpc_account_response(request_id, ok, error, data)
```

- Both RPCs live on the **Network autoload** (`/root/Network`) — scene RPC
  routing matches on node path, so clients must send from their own Network
  node, never from some other scene node.
- `request_id` is chosen by the client (any unique int) and echoed back; the
  client matches responses to requests on it.
- `action` is one of: `create`, `login`, `logout`, `validate`.
- `secret` is the **password** for create/login and the **session token** for
  logout/validate. `email` is only used for create/login (send `""` for the
  others). `username` is only used for `create` (send `""` otherwise).

### Client usage pattern (GDScript)

```gdscript
func account_rpc(action: String, email: String, secret: String, username: String = "") -> Dictionary:
    # ... wire a one-shot connection to Network.account_response that matches
    # on request_id, then:
    Network.rpc_account_request.rpc_id(1, request_id, action, email, secret, username)
```

The Network autoload emits `account_response(request_id, ok, error, data)`
on the client when the server replies.

## Actions

| action | secret means | success `data` |
|---|---|---|
| `create` | password | `{user_id, email, username}` (email lowercased) |
| `login` | password | `{user_id, email, username, token, expires_at}` (unix seconds) |
| `logout` | session token | `{}` (idempotent — unknown tokens are OK) |
| `validate` | session token | `{user_id, email, username}` |

### `create`

- Email: case-insensitive uniqueness (stored normalized to lowercase),
  max 254 chars / 64 local part, must match `_EMAIL_RE` in AccountService.gd.
- Username: chosen **at sign-up and linked to the account permanently** —
  it is the leaderboard identity and is not editable anywhere (there is no
  username field in Settings). 1-16 printable characters after trimming,
  control characters stripped; otherwise `INVALID_USERNAME`.
- Password: **no strength policy** (Spec, 2026-12-19) — any non-empty
  password is accepted (empty is rejected as `INVALID_CREDENTIALS`).
- Duplicate email → `EMAIL_TAKEN`. A second account per email is never
  possible. Usernames are unique-per-account by construction but two
  accounts may share one (leaderboards disambiguate by session).
- Legacy accounts (created before usernames existed) keep their old display
  name / email local part as username via `_normalize_user_list`.
- Room create/join RPCs no longer carry a client-chosen name: the server
  stamps every player entry with the **account username** resolved from the
  session token, so the leaderboard name can never be claimed or changed
  client-side.

### `login`

- Unknown email and wrong password both return `INVALID_CREDENTIALS`
  (no user enumeration), and unknown emails still pay a full KDF against a
  server-side dummy hash (no timing enumeration).
- Success returns a **session token**: 256-bit hex (64 chars) from
  `/dev/urandom`, 30-day **sliding** expiry (each `validate` refreshes it).
  Max 10 live sessions per user; the oldest is evicted when the cap is hit.
- Brute force: **5 failed logins per connection ⇒ 60 s lockout**
  (`RATE_LIMITED` even for the correct password). The counter is per peer id
  and cleared on successful login or disconnect.

### `logout` / `validate`

- Malformed tokens (wrong length / non-hex) → `INVALID_SESSION`.
- `logout` revokes the session; it is idempotent (revoking an unknown
  token still returns ok=true).
- Expired or unknown tokens → `INVALID_SESSION`.

## Error codes

`ok=false`, `error` is one of:

`INVALID_EMAIL` · `INVALID_USERNAME` · `EMAIL_TAKEN` · `INVALID_CREDENTIALS` ·
`INVALID_SESSION` · `RATE_LIMITED` · `UNKNOWN_ACTION`

The **client** `Session` autoload additionally reports transport-level
errors that never come from the server: `NOT_CONNECTED` (no peer) and
`TIMEOUT` (no response in 15 s).

## Client session (`Session` autoload)

`scripts/Session.gd` is the only place that talks the account protocol on
the client:

- `create_account(email, password)` / `login(email, password)` /
  `logout()` / `validate()` — one awaitable round-trip each, returning
  `{ok, error, data}`. `login` stores the returned session and emits
  `session_changed`.
- **Persistence**: `user://session.json` — `schema_version` envelope with
  `token`, `user_id`, `email`, `expires_at`, written atomically
  (tmp + rename). The token is the **only** credential ever stored on the
  client; no password is kept. The file is deleted on logout and on a
  malformed read.
- **Restore semantics**: a restored session is *optimistic*
  (`is_logged_in = true`) until `validate()` confirms it. The Lobby calls
  `validate()` after every successful connection. `validate()` clears the
  session only on a definitive server rejection — `NOT_CONNECTED`/`TIMEOUT`
  are inconclusive and keep the session (a slow first connection must not
  nuke a good login).

## UI (`scenes/AccountPanel.tscn`, `scripts/AccountPanel.gd`)

- Opened from the **Sign in / Signed in** button in the Lobby
  (`Lobby.gd` keeps the button label in sync via `Session.session_changed`).
- Two modes — **Log in** and **Sign up** (same fields; the submit button
  differs). Password fields mask with `*` (the pixel font has no bullet
  glyph, so the engine's default `•` renders as tofu). After a successful
  `create` the panel immediately `login`s, so the user lands signed in.
- Every server error code maps to a player-facing message; transport errors
  say so explicitly. The panel never shows raw error codes.
- While signed in the form is replaced by the identity label + **Log out**
  button. Logout is best-effort: the local session is always cleared (the
  server-side session then lives out its sliding TTL if unreachable).

## Protected game actions

Room **create** and **join** are the protected game actions:

- `Network.rpc_create_room(level, local_count, device_id, host_username,
  session_token)` and `Network.rpc_join_room(code, local_count, device_id,
  peer_username, session_token)` now take a **session token** (the login
  response's `token`) as their last argument.
- The server (`Network._session_ok`) requires a valid session for both —
  a missing/invalid/expired token is rejected with
  `rpc_create_failed("NOT_AUTHENTICATED")` /
  `rpc_join_failed("NOT_AUTHENTICATED")`. `validate` is used for the check,
  which also slides the session's 30-day expiry, so active players stay
  logged in.
- Everything else (start game, player input, leaving) sits behind room
  membership, which in turn sits behind this gate.
- Client UX (`Lobby.gd`): create/join while unsigned in opens the account
  panel instead of sending a doomed request; a `NOT_AUTHENTICATED`
  rejection (e.g. session revoked on another device while connected)
  re-opens it with an explanation. `rpc_join_failed()` with an empty reason
  keeps the legacy "connection problem" behavior for old servers.

## Credentials & storage

- **Password hashing: PBKDF2-HMAC-SHA256**, 210,000 iterations, per-user
  16-byte salt, 32-byte digest. Stored string (self-describing, iteration
  count per hash so it can be raised later):

  ```
  pbkdf2_sha256$210000$<salt_base64>$<digest_base64>
  ```

  HMAC-SHA256 and PBKDF2 are built on the engine's native SHA-256
  (`HashingContext`); a pure-GDScript SHA-256 reference implementation is
  kept in PasswordHasher and cross-checked against the native one in tests.
- **Files** (JSON, one per store, each wrapped in a `schema_version`
  envelope — see `docs/migrations.md`):
  - `users.json` — `id` (`usr_` + 24 hex), `email`, `email_key` (lowercase),
    `display_name`, `password_hash`, `created_at`, `updated_at`
    (ISO-8601 UTC with `Z`).
  - `sessions.json` — token → `{token, user_id, email_key, created_at,
    expires_at, last_validated_at}` (unix seconds).
- **Location**: `--accounts_dir=<path>` CLI arg; otherwise `/app/data`
  when that directory exists (the container's mounted volume), else
  `user://data`. **Accounts must live under the mounted volume** —
  `user://` is wiped on every deploy (see `docs/accounts-baseline.md`).
- Writes are atomic (write `.tmp`, then `rename` over the target) so a crash
  mid-write cannot truncate a credential file.
- **Nothing sensitive is logged**: only the lowercased email is printed;
  passwords, tokens, and digests never reach the log or any file.

## Testing

```
bash tests/run_accounts_tests.sh
```

1. Unit store tests (`tests/test_accounts_store.gd`) — crypto
   known-answer vectors (SHA-256, HMAC, PBKDF2, base64; all computed
   independently in Python), account flows, rate limiting, persistence,
   v0→v1 migration, and the "no plaintext on disk" invariants.
2. Integration — a real dedicated server on `:7791` plus a WebSocket
   client scene exercising the full account protocol.
3. Session/UI integration — the same live server plus a second client
   exercising the client `Session` autoload (create/login/validate/logout
   and `user://session.json` persistence) and the protected room
   create/join gate (rejected without a valid session, accepted with one).
4. Storage/logging invariants — hash format, schema envelopes, and the
   test password absent from both the store files and the server log.

Exit 0 only if everything passes.

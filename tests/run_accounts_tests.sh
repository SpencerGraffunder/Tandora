#!/usr/bin/env bash
# Accounts test suite for Tandora.
#   1. unit store tests (godot -s, no network)
#   2. unit server-address selection tests (release vs staging vs local)
#   3. live integration: real dedicated server on a test port + WS client
#   4. invariants: no plaintext password in server log or on disk,
#      correct hash format, schema envelopes present.
# Exit 0 only if everything passes. Usage: bash tests/run_accounts_tests.sh

set -u
GODOT="${GODOT:-godot}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SERVER_PORT=7791
CLIENT_STRAY_PORT=7793
STORE_PORT=7794
TEST_PASSWORD='correct-horse-battery-staple-42!'

TMP="$(mktemp -d /tmp/tandora-accounts-test.XXXXXX)"
SERVER_PID=""
FAILURES=0

say() { printf '\n=== %s\n' "$*"; }
fail() { FAILURES=$((FAILURES + 1)); printf 'CHECK FAILED: %s\n' "$*"; }

cleanup() {
	if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
		kill -INT "$SERVER_PID" 2>/dev/null
		for _ in $(seq 1 20); do
			kill -0 "$SERVER_PID" 2>/dev/null || break
			sleep 0.5
		done
		kill -KILL "$SERVER_PID" 2>/dev/null
	fi
	wait "$SERVER_PID" 2>/dev/null
	rm -rf "$TMP"
}
trap cleanup EXIT

say "Godot: $("$GODOT" --version 2>/dev/null || echo missing)"
if ! "$GODOT" --version >/dev/null 2>&1; then
	echo "FATAL: godot not found (set GODOT=/path/to/godot)"
	exit 1
fi

say "Importing project (idempotent)"
"$GODOT" --headless --import >/dev/null 2>&1 || true

# ---------------------------------------------------------------- unit tests
say "1/4 unit store tests"
"$GODOT" --headless -s tests/test_accounts_store.gd \
	-- --port=$STORE_PORT --accounts_dir="$TMP/store" > "$TMP/store.log" 2>&1
STORE_RC=$?
grep -E "STORE_TEST (PASSED|FAILED)" "$TMP/store.log" || tail -20 "$TMP/store.log"
if [ $STORE_RC -ne 0 ]; then
	fail "unit store tests (rc=$STORE_RC, see $TMP/store.log)"
fi

# ------------------------------------------------- server-address unit tests
say "2/4 server address selection tests"
"$GODOT" --headless -s tests/test_server_address_selection.gd > "$TMP/serveraddr.log" 2>&1
ADDR_RC=$?
grep -E "SERVERADDR_TEST (PASSED|FAILED)|FAIL -" "$TMP/serveraddr.log" || tail -20 "$TMP/serveraddr.log"
if [ $ADDR_RC -ne 0 ]; then
	fail "server address tests (rc=$ADDR_RC, see $TMP/serveraddr.log)"
fi

# ------------------------------------------------------------- integration
say "3/4 integration (live server on :$SERVER_PORT + WS client)"
SERVER_LOG="$TMP/server.log"
"$GODOT" --headless --port=$SERVER_PORT --accounts_dir="$TMP/server_data" \
	> "$SERVER_LOG" 2>&1 &
SERVER_PID=$!

# Wait for the WebSocket listener (exported binaries buffer stdout — judge
# by the socket, not the log).
LISTENED=0
for _ in $(seq 1 120); do
	if (exec 3<>"/dev/tcp/127.0.0.1/$SERVER_PORT") 2>/dev/null; then
		exec 3>&- 3<&- 2>/dev/null
		LISTENED=1
		break
	fi
	if ! kill -0 "$SERVER_PID" 2>/dev/null; then
		break
	fi
	sleep 0.5
done
if [ "$LISTENED" -ne 1 ]; then
	fail "server did not start listening on :$SERVER_PORT"
	tail -30 "$SERVER_LOG"
fi

CLIENT_LOG="$TMP/client.log"
"$GODOT" --headless res://tests/test_accounts_network_client.tscn \
	-- --connect_port=$SERVER_PORT --port=$CLIENT_STRAY_PORT --accounts_dir="$TMP/client_data" \
	> "$CLIENT_LOG" 2>&1
CLIENT_RC=$?
grep -E "NETWORK_TEST (PASSED|FAILED)|FATAL|ok  -|FAIL" "$CLIENT_LOG"
if [ $CLIENT_RC -ne 0 ]; then
	fail "integration client (rc=$CLIENT_RC, see $CLIENT_LOG)"
fi

# UI-task integration: the Session autoload (create/login/validate/logout +
# user://session.json persistence) and the protected room create/join gate,
# against the same live server.
UINET_LOG="$TMP/uinet.log"
"$GODOT" --headless res://tests/test_account_session_client.tscn \
	-- --connect_port=$SERVER_PORT --port=$((CLIENT_STRAY_PORT + 1)) --accounts_dir="$TMP/uinet_data" \
	> "$UINET_LOG" 2>&1
UINET_RC=$?
grep -E "SESSION_UI_TEST (PASSED|FAILED)|FATAL|ok  -|FAIL" "$UINET_LOG"
if [ $UINET_RC -ne 0 ]; then
	fail "session UI client (rc=$UINET_RC, see $UINET_LOG)"
fi
if grep -qF "$TEST_PASSWORD" "$UINET_LOG"; then
	fail "plaintext test password found in session UI client log"
fi

# Stop the server (SIGINT => clean shutdown so buffered logs are flushed).
if kill -0 "$SERVER_PID" 2>/dev/null; then
	kill -INT "$SERVER_PID"
	for _ in $(seq 1 20); do
		kill -0 "$SERVER_PID" 2>/dev/null || break
		sleep 0.5
	done
	kill -KILL "$SERVER_PID" 2>/dev/null
fi
wait "$SERVER_PID" 2>/dev/null
SERVER_PID=""

# ---------------------------------------------------------------- invariants
say "4/4 storage & logging invariants"
USERS_JSON="$TMP/server_data/users.json"
SESSIONS_JSON="$TMP/server_data/sessions.json"

if [ ! -f "$USERS_JSON" ]; then
	fail "users.json not created at $USERS_JSON"
else
	if grep -qF "$TEST_PASSWORD" "$USERS_JSON"; then
		fail "plaintext test password found in users.json"
	fi
	if ! grep -qF 'pbkdf2_sha256$210000$' "$USERS_JSON"; then
		fail "users.json missing PBKDF2-SHA256 hash at expected cost"
	fi
	if ! grep -qF '"schema_version": 1' "$USERS_JSON"; then
		fail "users.json missing schema_version envelope"
	fi
fi
if [ -f "$SESSIONS_JSON" ]; then
	if ! grep -qF '"schema_version": 1' "$SESSIONS_JSON"; then
		fail "sessions.json missing schema_version envelope"
	fi
fi
if grep -qF "$TEST_PASSWORD" "$SERVER_LOG"; then
	fail "plaintext test password found in server log"
fi
if ! grep -qF "Ready to host at ws://0.0.0.0:$SERVER_PORT" "$SERVER_LOG"; then
	fail "server log missing startup line (log may not have flushed)"
fi

# Account panel shape (regression 2026-12-19: the sign-up confirm field was
# removed, and the password field must mask with '*' — the pixel font has no
# bullet glyph, so the engine default '•' rendered as tofu boxes).
if grep -q "ConfirmLineEdit" scenes/AccountPanel.tscn; then
	fail "AccountPanel.tscn still contains ConfirmLineEdit (confirm field must stay removed)"
fi
if ! grep -qF 'secret_character = "*"' scenes/AccountPanel.tscn; then
	fail 'AccountPanel.tscn PasswordLineEdit must set secret_character "*"'
fi
if grep -qi "confirm" scripts/AccountPanel.gd; then
	fail "AccountPanel.gd still references the confirm field"
fi

# Account-linked username (regression 2026-12-19: the username is picked at
# sign-up in the account panel and stored with the account — there must be no
# username editor in Settings and no client-supplied name on room RPCs).
if ! grep -q "UsernameLineEdit" scenes/AccountPanel.tscn; then
	fail "AccountPanel.tscn must contain the sign-up UsernameLineEdit"
fi
if grep -q "UsernameLineEdit\|UsernameWarningLabel" scenes/Lobby.tscn; then
	fail "Lobby.tscn still contains a username widget (username editing must stay removed)"
fi
if grep -q "username_lineedit\|_update_username_warning" scripts/Lobby.gd; then
	fail "Lobby.gd still wires a username editor"
fi
if grep -q "Network.username," scripts/Lobby.gd tests/live_e2e_client_a.gd tests/live_e2e_client_b.gd tests/color_host_client.gd tests/color_joiner_client.gd tests/test_account_session_client.gd; then
	fail "room RPC call still passes a client-chosen username"
fi
if ! grep -q "INVALID_USERNAME" scripts/AccountService.gd; then
	fail "AccountService.gd must validate the sign-up username"
fi

# ---------------------------------------------------------------- result
say "Result"
if [ "$FAILURES" -eq 0 ]; then
	echo "ALL ACCOUNTS TESTS PASSED"
	exit 0
else
	echo "ACCOUNTS TESTS FAILED: $FAILURES check(s)"
	exit 1
fi

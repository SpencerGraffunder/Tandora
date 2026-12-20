#!/usr/bin/env bash
# Player-colour tests for issue #16 ("tap your colour to cycle player colours").
#   1. unit: the colour model, the tap-cycle rule, and its identity with the
#      tile art the renderers already use (godot -s, no network)
#   2. lobby: the room's player chips as colour picker (headless scene, no server)
#   3. integration: a REAL local dedicated server + two WS clients, proving the
#      server owns colour changes and every peer in the room is told about them.
#
# LOCAL ONLY: step 3 talks to a server started on 127.0.0.1 and creates
# throwaway @tandora.test accounts in that server's own data dir — it never
# touches the deployed server or its accounts.
#
# Exit 0 only if everything passes. Usage: bash tests/run_player_color_tests.sh
set -u
GODOT="${GODOT:-godot}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SERVER_PORT=7798
HOST_PORT=7799
JOINER_PORT=7800

TMP="$(mktemp -d /tmp/tandora-color-test.XXXXXX)"
SERVER_PID=""
HOST_PID=""
JOINER_PID=""
FAILURES=0

say() { printf '\n=== %s\n' "$*"; }
fail() { FAILURES=$((FAILURES + 1)); printf 'CHECK FAILED: %s\n' "$*"; }

cleanup() {
	for pid_var in JOINER_PID HOST_PID; do
		local pid="${!pid_var}"
		if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null; fi
	done
	if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
		kill -INT "$SERVER_PID" 2>/dev/null
		for _ in $(seq 1 20); do
			kill -0 "$SERVER_PID" 2>/dev/null || break
			sleep 0.5
		done
		kill -KILL "$SERVER_PID" 2>/dev/null
	fi
	wait 2>/dev/null
	# KEEP_TMP=1 leaves the server/client logs and marker files behind for
	# debugging a failure.
	if [ "${KEEP_TMP:-0}" = "1" ]; then
		printf '\n=== logs kept in %s\n' "$TMP"
	else
		rm -rf "$TMP"
	fi
}
trap cleanup EXIT

say "Godot: $("$GODOT" --version 2>/dev/null || echo missing)"
if ! "$GODOT" --version >/dev/null 2>&1; then
	echo "FATAL: godot not found (set GODOT=/path/to/godot)"
	exit 1
fi

say "Importing project (idempotent)"
"$GODOT" --headless --import >/dev/null 2>&1 || true

# --------------------------------------------------------------------- unit
say "1/4 colour model unit tests"
"$GODOT" --headless -s tests/test_player_colors.gd -- --port=$((JOINER_PORT + 1)) \
	> "$TMP/unit.log" 2>&1
UNIT_RC=$?
grep -E "PLAYERCOLORS_TEST (PASSED|FAILED)|COLORS TEST FAILED" "$TMP/unit.log" || tail -20 "$TMP/unit.log"
if [ $UNIT_RC -ne 0 ]; then
	fail "colour model unit tests (rc=$UNIT_RC, see log above)"
fi

# ---------------------------------------------------------------- lobby chips
say "2/4 lobby colour-chip tests"
"$GODOT" --headless res://tests/test_player_color_chips.tscn -- --port=$((JOINER_PORT + 2)) \
	> "$TMP/chips.log" 2>&1
CHIPS_RC=$?
grep -E "ALL CHECKS PASSED|CHECK FAILED|SCRIPT ERROR" "$TMP/chips.log" || tail -20 "$TMP/chips.log"
if [ $CHIPS_RC -ne 0 ]; then
	fail "lobby colour-chip tests (rc=$CHIPS_RC, see log above)"
fi

# ---------------------------------------------------------- next-piece preview
say "3/4 next-piece preview colour tests"
"$GODOT" --headless res://tests/test_next_piece_colors.tscn -- --port=$((JOINER_PORT + 3)) \
	> "$TMP/preview.log" 2>&1
PREVIEW_RC=$?
grep -E "NEXT_PIECE_COLOR_TEST (PASSED|FAILED)|CHECK FAILED|SCRIPT ERROR" "$TMP/preview.log" || tail -20 "$TMP/preview.log"
if [ $PREVIEW_RC -ne 0 ]; then
	fail "next-piece preview colour tests (rc=$PREVIEW_RC, see log above)"
fi

# ------------------------------------------------------------- integration
say "4/4 integration (local server on :$SERVER_PORT + two WS clients)"
SERVER_LOG="$TMP/server.log"
"$GODOT" --headless --port=$SERVER_PORT --accounts_dir="$TMP/server_data" \
	> "$SERVER_LOG" 2>&1 &
SERVER_PID=$!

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

HOST_LOG="$TMP/host.log"
"$GODOT" --headless res://tests/color_host_client.tscn \
	-- --connect_port=$SERVER_PORT --port=$HOST_PORT > "$HOST_LOG" 2>&1 &
HOST_PID=$!

# The host publishes its room code once the room exists; start the joiner as
# soon as it appears (same pattern as run_live_e2e.sh).
ROOM_CODE=""
for _ in $(seq 1 120); do
	if grep -q "^COLOR_A ROOM_CODE " "$HOST_LOG" 2>/dev/null; then
		ROOM_CODE="$(grep -m1 '^COLOR_A ROOM_CODE ' "$HOST_LOG" | awk '{print $3}')"
		break
	fi
	if ! kill -0 "$HOST_PID" 2>/dev/null; then
		break
	fi
	sleep 1
done

JOINER_LOG="$TMP/joiner.log"
if [ -n "$ROOM_CODE" ]; then
	say "host created room $ROOM_CODE — starting joiner"
	"$GODOT" --headless res://tests/color_joiner_client.tscn \
		-- --connect_port=$SERVER_PORT --port=$JOINER_PORT > "$JOINER_LOG" 2>&1 &
	JOINER_PID=$!
else
	say "host produced no room code — skipping the joiner"
	: > "$JOINER_LOG"
fi

wait "$HOST_PID"
HOST_RC=$?
JOINER_RC=0
if [ -n "$JOINER_PID" ]; then
	wait "$JOINER_PID"
	JOINER_RC=$?
fi

echo "---- host log ----"
grep -E "COLOR_A ROOM_CODE|ok  -|FAIL|COLOR_HOST (PASSED|FAILED)|SCRIPT ERROR" "$HOST_LOG" || tail -30 "$HOST_LOG"
echo "---- joiner log ----"
grep -E "ok  -|FAIL|COLOR_JOINER (PASSED|FAILED)|SCRIPT ERROR" "$JOINER_LOG" || tail -30 "$JOINER_LOG"

if [ $HOST_RC -ne 0 ] || ! grep -q "COLOR_HOST PASSED" "$HOST_LOG"; then
	fail "colour host client (rc=$HOST_RC, see log above)"
fi
if [ -n "$JOINER_PID" ]; then
	if [ $JOINER_RC -ne 0 ] || ! grep -q "COLOR_JOINER PASSED" "$JOINER_LOG"; then
		fail "colour joiner client (rc=$JOINER_RC, see log above)"
	fi
else
	fail "no room code from the host — the two-client flow was not exercised"
fi

if ! grep -q "Ready to host at ws://0.0.0.0:$SERVER_PORT" "$SERVER_LOG"; then
	fail "server log missing startup line (log may not have flushed)"
fi
if grep -qE "SCRIPT ERROR" "$SERVER_LOG"; then
	fail "server reported script errors during the colour flow"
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

# ---------------------------------------------------------------- result
say "Result"
if [ "$FAILURES" -eq 0 ]; then
	echo "ALL PLAYER COLOUR TESTS PASSED"
	exit 0
else
	echo "PLAYER COLOUR TESTS FAILED: $FAILURES check(s)"
	exit 1
fi

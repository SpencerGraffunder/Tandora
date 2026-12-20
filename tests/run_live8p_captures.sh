#!/usr/bin/env bash
# Live 8-player capture against the DEV server (default) with two real game
# clients (4 local players each). Writes game-host.png / game-joiner.png.
#   usage: bash tests/run_live8p_captures.sh <out_dir> [server_url]
# Not part of CI: needs the live staging server. Exits non-zero on failure.
set -u
GODOT="${GODOT:-godot}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
OUT="${1:?usage: run_live8p_captures.sh <out_dir> [server_url]}"
SERVER="${2:-wss://tandora-dev.nuclearquads.com/ws}"
TS=$(date +%s)
COORD="$ROOT/tmp-live8p-$TS.txt"
mkdir -p "$OUT"
rm -f "$COORD"
"$GODOT" --headless --import >/dev/null 2>&1 || true

cleanup() { rm -f "$COORD"; }
trap cleanup EXIT

run_role() { # role email log
	local role=$1 email=$2 log=$3
	TANDORA_SERVER_URL="$SERVER" xvfb-run -a -s "-screen 0 540x960x24" \
		"$GODOT" --path . res://tests/live8p.tscn --resolution 540x960 \
		-- "--role=$role --email=$email --coord=$COORD --out_dir=$OUT" \
		> "$log" 2>&1
}

run_role host "live8p-$TS-host@tandora.test" "$OUT/host.log" &
HOST_PID=$!
run_role joiner "live8p-$TS-joiner@tandora.test" "$OUT/joiner.log" &
JOIN_PID=$!

rc=0
wait "$HOST_PID" || { echo "HOST FAILED (see $OUT/host.log)"; tail -5 "$OUT/host.log"; rc=1; }
wait "$JOIN_PID" || { echo "JOINER FAILED (see $OUT/joiner.log)"; tail -5 "$OUT/joiner.log"; rc=1; }
grep -h "LIVE8P_DONE" "$OUT/host.log" "$OUT/joiner.log" || rc=1
ls -la "$OUT"/*.png 2>/dev/null || rc=1
[ $rc -eq 0 ] && echo "LIVE8P CAPTURES DONE -> $OUT"
exit $rc

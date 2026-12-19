#!/usr/bin/env bash
# Popup/UI contract tests for the lobby (no network, no live server).
# Each test is a scene with autoloads; the test itself exits 0/1.
# Exit 0 only if every test passes. Usage: bash tests/run_popup_tests.sh
set -u
GODOT="${GODOT:-godot}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Port for the throwaway dedicated server a headless run spins up; kept off
# 7777 so a real/dev server can stay up while tests run.
TEST_PORT="${TEST_PORT:-7781}"

FAILURES=0
for t in res://tests/test_how_to_play.tscn; do
	printf '\n=== %s\n' "$t"
	if "$GODOT" --headless "$t" -- --port="$TEST_PORT" 2>&1; then
		echo "PASS: $t"
	else
		echo "FAIL: $t"; FAILURES=$((FAILURES + 1))
	fi
done

printf '\n=== Result\n'
if [ "$FAILURES" -eq 0 ]; then
	echo "ALL POPUP TESTS PASSED"
else
	echo "$FAILURES TEST(S) FAILED"
	exit 1
fi

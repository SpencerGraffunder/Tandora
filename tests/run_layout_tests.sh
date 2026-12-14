#!/usr/bin/env bash
# Headless layout/gameboard unit tests (no network, no dedicated server).
#   godot -s <test>.gd runs each as a MainLoop; the test calls quit(0)/quit(1).
# Exit 0 only if every test passes. Usage: bash tests/run_layout_tests.sh
set -u
GODOT="${GODOT:-godot}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FAILURES=0
for t in tests/test_gameboard_layout.gd tests/test_gameboard_clear_animation.gd; do
	printf '\n=== %s\n' "$t"
	if "$GODOT" --headless -s "$t" 2>&1; then
		echo "PASS: $t"
	else
		echo "FAIL: $t"; FAILURES=$((FAILURES + 1))
	fi
done

printf '\n=== Result\n'
if [ "$FAILURES" -eq 0 ]; then
	echo "ALL LAYOUT TESTS PASSED"
else
	echo "$FAILURES TEST(S) FAILED"
	exit 1
fi

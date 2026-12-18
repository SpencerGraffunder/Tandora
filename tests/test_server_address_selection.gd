extends SceneTree
## Unit tests for scripts/ServerAddress.gd — which server a build talks to.
## Run: godot --headless -s tests/test_server_address_selection.gd
## Exits 0 on success, 1 on any failure.
##
## The four rules (docs/environments.md): explicit override wins, then the
## `local` feature tag (loopback), then `dev` (staging build of the default
## branch), then the release server. Feature tags are passed in as booleans, so
## every branch is reachable here without exporting a build; CI additionally
## asserts the real exported binaries print the address this returns.
##
## Pitfall honoured: quit() only schedules the exit, so failures are accumulated
## and quit() is called exactly once at the end.

var failures: int = 0


func _init() -> void:
	var sa: GDScript = load("res://scripts/ServerAddress.gd")
	_check("ServerAddress.gd loads", sa != null)
	if sa == null:
		print("SERVERADDR_TEST FAILED (script did not load)")
		quit(1)
		return

	# ── No override, no feature tags -> release server ──────────────────────
	var got: Dictionary = sa.resolve("", false, false, 7777)
	_eq("plain source run -> release", got["address"], "tandoraserver.nuclearquads.com")
	_eq("release -> wss", got["wss"], true)
	_eq("release -> source label", got["source"], "release")

	# ── Feature-tag branches ────────────────────────────────────────────────
	got = sa.resolve("", true, false, 7780)
	_eq("local tag -> loopback with the runtime port", got["address"], "127.0.0.1:7780")
	_eq("local tag -> plain ws", got["wss"], false)

	got = sa.resolve("", false, true, 7777)
	_eq("dev tag -> staging host+path", got["address"], "tandora-dev.nuclearquads.com/ws")
	_eq("dev tag -> wss", got["wss"], true)

	# `local` outranks `dev` (a local build must never phone staging).
	got = sa.resolve("", true, true, 7777)
	_eq("local outranks dev", got["address"], "127.0.0.1:7777")

	# ── Override with an explicit scheme ────────────────────────────────────
	got = sa.resolve("wss://example.test:9443/ws", false, false, 7777)
	_eq("wss:// keeps host+path", got["address"], "example.test:9443/ws")
	_eq("wss:// -> USE_WSS", got["wss"], true)

	got = sa.resolve("ws://127.0.0.1:7777", false, true, 7777)
	_eq("ws:// strips the scheme", got["address"], "127.0.0.1:7777")
	_eq("ws:// -> plain ws", got["wss"], false)
	_eq("override outranks the dev tag", got["source"], "override")

	# ── Schemeless override: loopback/LAN -> ws, public -> wss ──────────────
	for bare in ["127.0.0.1:7777", "localhost:7777", "::1:7777", "192.168.4.200:8199", "10.0.0.5:7777"]:
		got = sa.resolve(bare, false, false, 7777)
		_eq("bare '%s' -> plain ws" % bare, got["wss"], false)
		_eq("bare '%s' used verbatim" % bare, got["address"], bare)

	for bare in ["tandora-dev.nuclearquads.com", "tandora-dev.nuclearquads.com/ws", "example.test"]:
		got = sa.resolve(bare, false, false, 7777)
		_eq("bare '%s' -> wss" % bare, got["wss"], true)
		_eq("bare '%s' used verbatim" % bare, got["address"], bare)

	if failures == 0:
		print("SERVERADDR_TEST PASSED")
		quit(0)
	else:
		print("SERVERADDR_TEST FAILED (%d check(s))" % failures)
		quit(1)


func _check(label: String, ok: bool) -> void:
	if ok:
		print("  ok  - ", label)
	else:
		failures += 1
		print("  FAIL - ", label)


func _eq(label: String, got, want) -> void:
	if got == want:
		print("  ok  - ", label)
	else:
		failures += 1
		print("  FAIL - %s: got %s, want %s" % [label, str(got), str(want)])

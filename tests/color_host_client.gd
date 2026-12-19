extends Node
## Colour round-trip over a REAL WebSocket dedicated server (issue #16).
##
## This is the ROOM HOST: it creates a room, waits for a joiner, exercises
## "tap my colour chip" end to end, and asserts that the server's echo — not the
## local request — is what changes the palette. The joiner half lives in
## tests/color_joiner_client.gd and checks that the SAME change reaches a peer
## that never asked for it. Started by tests/run_player_color_tests.sh:
##
##   godot --headless res://tests/color_host_client.tscn \
##     -- --connect_port=<server port> --port=<this client's stray port>
##
## Exits 0 on success, 1 on any failure.

const TEST_PASSWORD := "colour-cycle-test-password-42!"
const ROOM_FILE := "user://color_test_room.txt"
const DONE_FILE := "user://color_test_done.txt"
const STEP_TIMEOUT_MS := 25000
const GLOBAL_TIMEOUT_MS := 150000

var failures := 0
var _deadline_ms := 0
var _test_email := ""
var _room_code := ""

class _Waiter:
	signal done
	## Every emission since arming, in arrival order. Godot drops a signal that
	## is emitted while no coroutine is parked on it, so the armed lambda buffers
	## instead — that is what makes it safe to arm a wait *before* sending the
	## request the signal answers.
	var arrivals: Array = []
	var timed_out := false

	func deliver(in_value) -> void:
		arrivals.append(in_value)
		done.emit()

	func mark_timeout() -> void:
		timed_out = true
		done.emit()

func _ready() -> void:
	_test_email = "tandora-color-host-%d@tandora.test" % int(Time.get_unix_time_from_system())
	_reset_shared_state()
	_deadline_ms = Time.get_ticks_msec() + GLOBAL_TIMEOUT_MS
	var port := _arg("--connect_port", "7792").to_int()
	print("[COLOR-A] connecting to ws://127.0.0.1:%d (email=%s)" % [port, _test_email])
	var peer := WebSocketMultiplayerPeer.new()
	if peer.create_client("ws://127.0.0.1:%d" % port) != OK:
		_fail("create_client failed")
		return
	Network.multiplayer.multiplayer_peer = peer
	Network.multiplayer.connected_to_server.connect(_on_connected)
	Network.multiplayer.connection_failed.connect(func(): _fail("connection failed"))

func _process(_delta: float) -> void:
	if Time.get_ticks_msec() > _deadline_ms:
		_fail("global timeout reached (room='%s')" % _room_code)

func _on_connected() -> void:
	Network.username = "colour-host"
	_run_flow()

# ---- the flow ----

func _run_flow() -> void:
	print("[COLOR-A] 1. account")
	var r: Dictionary = await Session.create_account(_test_email, TEST_PASSWORD)
	_check("create_account ok", bool(r["ok"]))
	r = await Session.login(_test_email, TEST_PASSWORD)
	_check("login ok", bool(r["ok"]) and Session.session_token.length() == 64)

	print("[COLOR-A] 2. create room with 2 local players")
	var room_token := _arm(Network.room_created)
	var reject_token := _arm(Network.create_failed, 2000)
	Network.rpc_create_room.rpc_id(1, 0, 2, "color-test-host", Network.username, Session.session_token)
	var code: Variant = await _wait(room_token, "room_created")
	_disarm(room_token)
	if code == null:
		var why: Variant = await _wait(reject_token, "create_failed")
		_fail("create_room rejected (%s)" % [why])
		return
	_room_code = String(code[0])
	_check("room created", _room_code.length() > 0)
	_check("my first player is 0", Network.starting_player_number == 0)
	_write_room(_room_code)

	print("[COLOR-A] 3. palette defaults before anyone taps")
	_check("palette empty before any echo (defaults apply)", Network.player_colors.is_empty())
	_check("slot 0 default colour", Network.get_player_color(0) == 0)
	_check("slot 1 default colour", Network.get_player_color(1) == 1)

	print("[COLOR-A] 4. wait for the joiner to sit down in the room")
	var updated_token := _arm(Network.room_updated, 90000)
	var updated: Variant = await _wait(updated_token, "the joiner to join")
	_disarm(updated_token)
	if updated == null:
		return
	# Host owns slots 0-1 (2 local players), joiner adds one → 3 seats.
	_check("room now has 3 seats", int(updated[0]) == 3)

	# Handshake: the two clients take turns, so a colour change can never answer
	# the wrong wait. .READY opens the joiner's turn, .TAPPED hands it back.
	# Arm first — the joiner's change lands the moment it sees .READY.
	# One listener for the joiner's whole turn: it emits twice (the tap, then the
	# swap that keeps colours unique), and both answers arrive on this token.
	var peer_token := _arm(Network.player_color_changed, 90000)
	_write_marker(DONE_FILE + ".READY", "host-in-room")

	print("[COLOR-A] 5. the joiner's tap reaches me unprompted")
	if not await _wait_for_marker(DONE_FILE + ".TAPPED", "the joiner's turn"):
		return
	var peer_echo: Variant = await _wait(peer_token, "the joiner's colour change")
	if peer_echo == null:
		return
	_check("joiner changed slot 2", int(peer_echo[0]) == 2)
	_check("joiner's colour reaches me", int(peer_echo[1]) == 4)
	_check("joiner's colour is recorded here", Network.get_player_color(2) == 4)
	_check("my own seats still read their defaults",
		Network.get_player_color(0) == 0 and Network.get_player_color(1) == 1)
	# The joiner took colour 4, which was seat 4's default. The server never lets
	# two players wear the same colour, so it echoes a second change handing
	# colour 2 (the joiner's old one) to seat 4.
	var swap_echo: Variant = await _wait(peer_token, "the seat the joiner took from", 2)
	_disarm(peer_token)
	if swap_echo == null:
		return
	_check("swap echo names seat 4", int(swap_echo[0]) == 4)
	_check("swap echo carries the freed colour", int(swap_echo[1]) == 2)

	print("[COLOR-A] 6. tap my chip: slot 0 -> colour 3, echoed back to me")
	var echo_token := _arm(Network.player_color_changed)
	Network.rpc_set_player_color.rpc_id(1, 0, 3)
	var echo: Variant = await _wait(echo_token, "my own colour change")
	if echo == null:
		return
	_check("echo names slot 0", int(echo[0]) == 0)
	_check("echo carries colour 3", int(echo[1]) == 3)
	_check("palette stores colour 3", Network.get_player_color(0) == 3)
	_check("the joiner's colour survived my tap", Network.get_player_color(2) == 4)
	var my_swap: Variant = await _wait(echo_token, "the seat I took colour 3 from", 2)
	_disarm(echo_token)
	if my_swap == null:
		return
	_check("my swap echo names seat 3", int(my_swap[0]) == 3)
	_check("my swap echo frees my old colour", int(my_swap[1]) == 0)

	print("[COLOR-A] 7. the finished palette travels with the game start")
	# The joiner raises .CHECKED only after its own rejection checks, so
	# starting here cannot race its silence assertions.
	if not await _wait_for_marker(DONE_FILE + ".CHECKED", "the joiner's checks"):
		return
	# rpc_game_starting swaps in the game scene, which frees the scene this node
	# was started from — park ourselves on the window root so the remaining
	# assertions still run.
	_stay_alive_across_scene_switch()
	_write_marker(DONE_FILE + ".START", "starting")
	Network.rpc_start_game.rpc_id(1)
	for _i in range(240):
		if not Network.last_game_start_palette.is_empty():
			break
		await get_tree().process_frame
	_check("start carried a palette", not Network.last_game_start_palette.is_empty())
	if not Network.last_game_start_palette.is_empty():
		_check("start palette holds my colour at slot 0",
			int(Network.last_game_start_palette[0]) == 3)
	_check("palette still holds my colour after start", Network.get_player_color(0) == 3)

	print("[COLOR-A] 8. after the start the server refuses further taps")
	Network.rpc_set_player_color.rpc_id(1, 0, 6)
	_check("no echo after the game started", await _quiet(Network.player_color_changed, 4000))
	_check("colour unchanged after refusal", Network.get_player_color(0) == 3)

	await _logout()
	_finish()

func _logout() -> void:
	if Session.is_logged_in:
		var _r: Dictionary = await Session.logout()

func _finish() -> void:
	if failures == 0:
		print("COLOR_HOST PASSED")
		get_tree().quit(0)
	else:
		printerr("COLOR_HOST FAILED: %d assertion(s) failed" % failures)
		get_tree().quit(1)

# ---- helpers ----

func _reset_shared_state() -> void:
	# The joiner runs with the same user:// dir, so a leftover session or marker
	# from a previous run must not leak into this one.
	if FileAccess.file_exists("user://session.json"):
		DirAccess.remove_absolute("user://session.json")
	if Session.is_logged_in:
		Session._clear_session()
	for path in [ROOM_FILE, DONE_FILE, DONE_FILE + ".READY", DONE_FILE + ".TAPPED",
			DONE_FILE + ".CHECKED", DONE_FILE + ".START"]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)

## Polls for a marker file the other client raises; false if the clock ran out.
func _wait_for_marker(path: String, label: String) -> bool:
	while not FileAccess.file_exists(path):
		await get_tree().create_timer(0.1).timeout
		if Time.get_ticks_msec() > _deadline_ms:
			_fail("timed out waiting for %s (%s)" % [label, path])
			return false
	return true

func _stay_alive_across_scene_switch() -> void:
	# Being the current scene is the problem, not the parent: rpc_game_starting
	# frees the current scene, so park this node under the Network autoload —
	# that survives the switch and keeps get_tree() valid.
	if get_parent() == Network:
		return
	get_parent().remove_child(self)
	Network.add_child(self)

func _write_marker(path: String, value: String) -> void:
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_fail("cannot write marker %s" % path)
		return
	f.store_string(value)
	f.flush()
	f.close()

func _write_room(code: String) -> void:
	var f: FileAccess = FileAccess.open(ROOM_FILE, FileAccess.WRITE)
	if f == null:
		_fail("cannot write room file")
		return
	f.store_string(code)
	f.flush()
	f.close()
	print("COLOR_A ROOM_CODE %s" % code)

## Arm a listener NOW — before sending the request whose answer it is — and let
## it accumulate every emission for timeout_ms. The lambda's arity has to match
## the signal exactly, so it is read from the signal's own metadata (Network
## mixes 0-, 1- and 2-argument signals).
func _arm(sig: Signal, timeout_ms: int = STEP_TIMEOUT_MS) -> Dictionary:
	var waiter := _Waiter.new()
	var count: int = 0
	for info in sig.get_object().get_signal_list():
		if String(info.get("name", "")) == sig.get_name():
			count = (info.get("args", []) as Array).size()
			break
	var conn: Callable
	if count == 2:
		conn = func(a, b): waiter.deliver([a, b])
	elif count == 1:
		conn = func(a): waiter.deliver([a])
	else:
		conn = func(): waiter.deliver([])
	sig.connect(conn)
	var timer := get_tree().create_timer(timeout_ms / 1000.0)
	timer.timeout.connect(waiter.mark_timeout)
	return {"signal": sig, "conn": conn, "waiter": waiter}

## Await the nth emission of an armed signal (null once the window has closed).
func _wait(token: Dictionary, label: String, nth: int = 1, fail_on_timeout: bool = true) -> Variant:
	var waiter: _Waiter = token["waiter"]
	while waiter.arrivals.size() < nth:
		if waiter.timed_out:
			_disarm(token)
			if fail_on_timeout:
				_fail("timeout waiting for %s" % label)
			return null
		await waiter.done
	return waiter.arrivals[nth - 1]

func _disarm(token: Dictionary) -> void:
	var sig: Signal = token["signal"]
	if sig.is_connected(token["conn"]):
		sig.disconnect(token["conn"])

## True when `sig` stays silent for the whole window: a rejected request must
## produce no echo at all, so silence IS the assertion.
func _quiet(sig: Signal, timeout_ms: int) -> bool:
	var token := _arm(sig, timeout_ms)
	return await _wait(token, "silence", 1, false) == null

func _check(label: String, ok: bool) -> void:
	if ok:
		print("ok  - " + label)
	else:
		failures += 1
		printerr("FAIL - " + label)

func _fail(label: String) -> void:
	failures += 1
	printerr("FAIL - " + label)
	_finish()

func _arg(prefix: String, fallback: String) -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with(prefix + "="):
			return arg.get_slice("=", 1)
	return fallback

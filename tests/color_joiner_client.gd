extends Node
## The joiner half of the colour round-trip test (issue #16), run against a REAL
## WebSocket dedicated server by tests/run_player_color_tests.sh:
##
##   godot --headless res://tests/color_joiner_client.tscn \
##     -- --connect_port=<server port> --port=<this client's stray port>
##
## It joins the room the host created, taps its own chip, and — crucially —
## asserts that the HOST's colour change arrives here unprompted and that the
## game start carries the agreed palette. Marker files under user:// keep the two
## clients strictly ordered, so no assertion can race a peer's request.
## Exits 0 on success, 1 on any failure.

const PlayerColorsScript = preload("res://scripts/PlayerColors.gd")

const TEST_PASSWORD := "colour-cycle-test-password-42!"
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
	_test_email = "tandora-color-joiner-%d@tandora.test" % int(Time.get_unix_time_from_system())
	_reset_shared_state()
	_deadline_ms = Time.get_ticks_msec() + GLOBAL_TIMEOUT_MS
	var port := _arg("--connect_port", "7793").to_int()
	print("[COLOR-B] connecting to ws://127.0.0.1:%d (email=%s)" % [port, _test_email])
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
	Network.username = "colour-joiner"
	_run_flow()

# ---- the flow ----

func _run_flow() -> void:
	print("[COLOR-B] 1. account")
	var r: Dictionary = await Session.create_account(_test_email, TEST_PASSWORD)
	_check("create_account ok", bool(r["ok"]))
	r = await Session.login(_test_email, TEST_PASSWORD)
	_check("login ok", bool(r["ok"]) and Session.session_token.length() == 64)

	print("[COLOR-B] 2. read the host's room code")
	_room_code = await _read_room_code()
	if _room_code == "":
		return

	print("[COLOR-B] 3. join")
	var joined_token := _arm(Network.room_joined)
	var reject_token := _arm(Network.join_failed, 2000)
	Network.rpc_join_room.rpc_id(1, _room_code, 1, "color-test-joiner", Network.username, Session.session_token)
	var joined: Variant = await _wait(joined_token, "the server's answer", 1, false)
	if joined == null:
		var why: Variant = await _wait(reject_token, "a rejection reason")
		_fail("join rejected (%s)" % [why])
		return
	# The host took 2 local seats, so this client opens at slot 2 and the room
	# holds 3 seats in total.
	_check("joined into a 3-seat room", int(joined[0]) == 3)
	_check("my first slot is 2", Network.starting_player_number == 2)
	_disarm(joined_token)

	print("[COLOR-B] 4. my chip defaults to my slot")
	_check("slot 2 default colour before tapping", Network.get_player_color(2) == 2)

	print("[COLOR-B] 5. tap my chip: slot 2 -> colour 4")
	# The two clients take turns (marker files under user://) so that a colour
	# change can never answer the wrong wait.
	if not await _wait_for_marker(DONE_FILE + ".READY", "the host to settle the room"):
		return
	var my_echo_token := _arm(Network.player_color_changed)
	Network.rpc_set_player_color.rpc_id(1, 2, 4)
	var my_echo: Variant = await _wait(my_echo_token, "my own colour change")
	if my_echo == null:
		return
	_check("echo names slot 2", int(my_echo[0]) == 2)
	_check("echo carries colour 4", int(my_echo[1]) == 4)
	_check("palette stores my colour", Network.get_player_color(2) == 4)
	# Colour 4 was seat 4's, so the server immediately echoes a second change
	# giving seat 4 my old colour. Waiting for it keeps the silence window below
	# clean: two players never end up wearing the same colour.
	var swap_echo: Variant = await _wait(my_echo_token, "the seat I took colour 4 from", 2)
	_disarm(my_echo_token)
	if swap_echo == null:
		return
	_check("swap echo names seat 4", int(swap_echo[0]) == 4)
	_check("swap echo carries my old colour", int(swap_echo[1]) == 2)
	_check("palette shows the swap", Network.get_player_color(4) == 2)

	print("[COLOR-B] 6. a colour I do not get is rejected without an echo")
	Network.rpc_set_player_color.rpc_id(1, 0, 5)  # a slot owned by the host
	Network.rpc_set_player_color.rpc_id(1, 2, PlayerColorsScript.COUNT)  # out of range
	Network.rpc_set_player_color.rpc_id(1, 2, 4)  # the colour I already have
	_check("no echo for a rejected request", await _quiet(Network.player_color_changed, 4000))
	_check("my colour unchanged after rejection", Network.get_player_color(2) == 4)
	_check("host's first slot untouched by my rejected attempt", Network.get_player_color(0) == 0)

	print("[COLOR-B] 7. the host's tap reaches me unprompted")
	var host_token := _arm(Network.player_color_changed, 90000)
	# Arm first, then hand the turn over: the host taps the moment it sees this.
	_write_marker(DONE_FILE + ".TAPPED", "joiner-done")
	var host_echo: Variant = await _wait(host_token, "the host's colour change")
	if host_echo == null:
		return
	_check("host changed slot 0", int(host_echo[0]) == 0)
	_check("host's colour reaches me", int(host_echo[1]) == 3)
	_check("both colours coexist",
		Network.get_player_color(0) == 3 and Network.get_player_color(2) == 4)
	_check("host's second local seat keeps its default", Network.get_player_color(1) == 1)
	var host_swap: Variant = await _wait(host_token, "the seat the host took colour 3 from", 2)
	_disarm(host_token)
	if host_swap == null:
		return
	_check("host's swap echo names seat 3", int(host_swap[0]) == 3)
	_check("host's swap echo frees its old colour", int(host_swap[1]) == 0)
	_check("untouched seat still reads its default", Network.get_player_color(5) == 5)

	print("[COLOR-B] 8. wait for the host to start the game")
	_write_marker(DONE_FILE + ".CHECKED", "checked")
	_stay_alive_across_scene_switch()
	if not await _wait_for_marker(DONE_FILE + ".START", "the host to start the game"):
		return

	print("[COLOR-B] 9. the start ships the agreed palette")
	# The scene switch that follows the start frees this node, so the wait is
	# bounded in frames and the host (which stays alive) re-asserts the same
	# palette in its own log.
	for _i in range(300):
		if not Network.last_game_start_palette.is_empty():
			break
		await get_tree().process_frame
	_check("start carried a palette", not Network.last_game_start_palette.is_empty())
	if not Network.last_game_start_palette.is_empty():
		_check("start palette slot 0 is the host's colour",
			int(Network.last_game_start_palette[0]) == 3)
	_check("palette applied locally: slot 0", Network.get_player_color(0) == 3)
	_check("palette applied locally: slot 2", Network.get_player_color(2) == 4)

	_finish()

func _finish() -> void:
	if failures == 0:
		print("COLOR_JOINER PASSED")
		get_tree().quit(0)
	else:
		printerr("COLOR_JOINER FAILED: %d assertion(s) failed" % failures)
		get_tree().quit(1)

# ---- helpers ----

func _reset_shared_state() -> void:
	# The host runs in the same user:// dir, so nothing from a previous run (or
	# from the host's session file) may leak into this one.
	if FileAccess.file_exists("user://session.json"):
		DirAccess.remove_absolute("user://session.json")
	if Session.is_logged_in:
		Session._clear_session()
	# The handshake markers belong to the host, which starts first and clears
	# them; deleting them here could wipe one the host has just raised.

func _read_room_code() -> String:
	var path := _arg("--room_file", "user://color_test_room.txt")
	for _i in range(360):
		if FileAccess.file_exists(path):
			var f: FileAccess = FileAccess.open(path, FileAccess.READ)
			if f != null:
				var code: String = f.get_as_text().strip_edges()
				f.close()
				if code != "":
					_check("room code picked up", code.length() > 0)
					return code
		await get_tree().create_timer(0.25).timeout
		if Time.get_ticks_msec() > _deadline_ms:
			break
	_fail("no room code from the host")
	return ""

## rpc_game_starting frees the current scene, and this node is part of it, so
## park under the Network autoload (which survives) to keep the last assertions
## — and get_tree() — alive across the switch.
func _stay_alive_across_scene_switch() -> void:
	if get_parent() == Network:
		return
	get_parent().remove_child(self)
	Network.add_child(self)

## Polls for a marker file the other client raises; false if the clock ran out.
func _wait_for_marker(path: String, label: String) -> bool:
	while not FileAccess.file_exists(path):
		await get_tree().create_timer(0.1).timeout
		if Time.get_ticks_msec() > _deadline_ms:
			printerr("FAIL - timed out waiting for %s (%s)" % [label, path])
			return false
	return true

func _write_marker(path: String, value: String) -> void:
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_fail("cannot write marker %s" % path)
		return
	f.store_string(value)
	f.flush()
	f.close()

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
				print("note - timed out waiting for %s" % label)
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

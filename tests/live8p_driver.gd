extends Node
## Live 8-player capture driver (real game, real server).
##
## Boots the REAL Lobby scene, plays like a human through the real widgets —
## account -> create room (4 local players) -> [joiner joins with 4 more] ->
## start game — then screenshots the live game window once Main.tscn is up,
## so the per-player next-piece colours can be reviewed with all 8 players
## in one room. Two processes (role=host, role=joiner) coordinate through a
## room-code file.
##
## Run one per device (see tests/run_live8p_captures.sh):
##   TANDORA_SERVER_URL=wss://host/ws xvfb-run -a -s "-screen 0 540x960x24" \
##     godot --path . res://tests/live8p.tscn --resolution 540x960 \
##     -- "--role=host --email=... --coord=/tmp/code --out_dir=/abs/dir"
##
## The driver node is attached directly to the WINDOW root, not the scene
## tree, so it survives the Lobby -> Main scene change the server triggers
## when the game starts.

const LOBBY_SCENE := "res://scenes/Lobby.tscn"
const MAIN_SCENE := "res://scenes/Main.tscn"
const PASS := "live8p-capture-pass"

var _role := "host"
var _email := ""
var _coord := ""
var _out_dir := "."
var _lobby: Control
var _connected := false
var _last_fail_reason := ""
var _room_total := 0


func _note_room_total(count: int, _level: int) -> void:
	_room_total = maxi(_room_total, count)


func _ready() -> void:
	# Connect BEFORE Lobby is instantiated (it boots + auto-connects the same
	# frame; connection_succeeded would otherwise race past us).
	Network.connection_succeeded.connect(func(): _connected = true)
	Network.connection_failed.connect(func(): _fail("connection failed"))
	# From t=0, so no room_updated can slip between create/join and a later
	# connect().
	Network.room_updated.connect(_note_room_total)
	for tok in _tokens():
		if tok.begins_with("--role="):
			_role = tok.trim_prefix("--role=")
		elif tok.begins_with("--email="):
			_email = tok.trim_prefix("--email=")
		elif tok.begins_with("--coord="):
			_coord = tok.trim_prefix("--coord=")
		elif tok.begins_with("--out_dir="):
			_out_dir = tok.trim_prefix("--out_dir=")
	_run()


func _tokens() -> PackedStringArray:
	var out: PackedStringArray = []
	for arg in OS.get_cmdline_user_args():
		out.append_array(arg.split(" ", false))
	return out


func _fail(msg: String) -> void:
	printerr("LIVE8P_FAIL[%s] %s" % [_role, msg])
	get_tree().quit(1)


func _wait_frames(n: int) -> void:
	for _i in range(n):
		await get_tree().process_frame


func _run() -> void:
	if _email == "" or _coord == "":
		_fail("missing --email/--coord")
		return
	# 1. Lobby booted (live8p.tscn changed the scene immediately).
	for _i in range(120):
		if get_tree().current_scene != null \
				and String(get_tree().current_scene.scene_file_path).ends_with("Lobby.tscn"):
			break
		await _wait_frames(5)
	_lobby = get_tree().current_scene
	if _lobby == null or not String(_lobby.scene_file_path).ends_with("Lobby.tscn"):
		_fail("lobby scene never became current")
		return

	# 2. Connected to the server (lobby auto-connects on boot).
	for _i in range(240):
		if _connected:
			break
		await _wait_frames(5)
	if not _connected:
		_fail("timed out connecting")
		return

	# 3. Account (unique per run; a rerun with the same email just logs in).
	# Mirrors AccountPanel: create alone returns no session token, so sign up
	# then follow with login to actually hold a session (product behaviour).
	var r: Dictionary = await Session.create_account(_email, PASS)
	if not r["ok"] or Session.session_token == "":
		r = await Session.login(_email, PASS)
	if not r["ok"] or not Session.is_logged_in:
		_fail("account: %s" % r["error"])
		return

	# 4. Room through the real widgets: 4 local players per device.
	# Two clients on one machine share /root/DeviceID's persisted id, which
	# the server would read as a host reconnect. Give each driver a distinct
	# seat identity like real devices on real browsers would have.
	_lobby.device_id = "live8p-%s-%d" % [_role, _email.hash()]
	_lobby.local_players_spinbox.value = 4
	print("LIVE8P_SPIN %d" % int(_lobby.local_players_spinbox.value))
	if _role == "host":
		_lobby.create_button.pressed.emit()
		_last_fail_reason = ""
		var code: Variant = await _wait_for(Network.room_created, 20.0, Network.create_failed)
		if code == null or (code as Array).is_empty():
			_fail("room create rejected/timed out (%s)" % _last_fail_reason)
			return
		var f := FileAccess.open(_coord, FileAccess.WRITE)
		if f == null:
			_fail("cannot write coord file %s" % _coord)
			return
		f.store_string(String(code[0]))
		f.close()
		print("LIVE8P_ROOM %s" % code[0])
	else:
		var code := ""
		for _i in range(360):  # 3 min grace for the host's account step
			if FileAccess.file_exists(_coord):
				var fr := FileAccess.open(_coord, FileAccess.READ)
				if fr != null:
					code = fr.get_as_text().strip_edges()
			if code != "":
				break
			await _wait_frames(15)
		if code == "":
			_fail("room code never appeared")
			return
		_lobby.room_code_input.text = code
		_lobby.join_button.pressed.emit()
		_last_fail_reason = ""
		var joined: Variant = await _wait_for(Network.room_joined, 20.0, Network.join_failed)
		if joined == null or (joined as Array).is_empty():
			_fail("join rejected/timed out (%s)" % _last_fail_reason)
			return
		if int(joined[0]) != 8:
			_fail("expected 8 players in room, got %d" % int(joined[0]))
			return

	# 5. Host waits for all 8 slots then starts the game.
	if _role == "host":
		# Listener connected at _ready; do NOT reset _room_total here or a
		# fast joiner's update could be wiped before we start polling.
		for _i in range(240):
			if _room_total >= 8:
				break
			await _wait_frames(15)
		if _room_total < 8:
			_fail("room never reached 8 players (saw %d)" % _room_total)
			return
		_lobby.start_button.pressed.emit()

	# 6. Wait for the game scene, let pieces spawn and previews fill, snap.
	for _i in range(360):
		if get_tree().current_scene != null \
				and String(get_tree().current_scene.scene_file_path).ends_with("Main.tscn"):
			break
		await _wait_frames(10)
	if get_tree().current_scene == null \
			or not String(get_tree().current_scene.scene_file_path).ends_with("Main.tscn"):
		_fail("game scene never started")
		return
	await _wait_frames(200)  # ~3s of live game
	var img := get_window().get_texture().get_image()
	var path := "%s/game-%s.png" % [_out_dir, _role]
	var err := img.save_png(ProjectSettings.globalize_path(path))
	if err != OK:
		_fail("save failed err=%d" % err)
		return
	print("LIVE8P_DONE %s %s" % [_role, path])
	get_tree().quit(0)


func _wait_for(ok_sig: Signal, timeout_s: float, fail_sig: Signal = Signal()) -> Variant:
	var waiter := SignalAwaiter.new()
	var ok_cb := func(_a = null, _b = null):
		if waiter.args == null:
			waiter.args = [_a, _b]
			waiter.done.emit()
	var fail_cb := func(_reason = null):
		if waiter.args == null:
			waiter.args = []
			_last_fail_reason = String(_reason)
			waiter.done.emit()
	ok_sig.connect(ok_cb, CONNECT_ONE_SHOT)
	if fail_sig != Signal():
		fail_sig.connect(fail_cb, CONNECT_ONE_SHOT)
	var t := get_tree().create_timer(timeout_s)
	t.timeout.connect(func():
		if waiter.args == null:
			waiter.args = []
			waiter.done.emit())
	await waiter.done
	return waiter.args


class SignalAwaiter:
	extends RefCounted
	signal done
	var args: Variant = null

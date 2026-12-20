extends Node

const PORT = 7777
var port: int = PORT  # overridable via --port=N (tests / side-by-side instances)
# Release/staging host selection lives in scripts/ServerAddress.gd (single
# source, unit-tested by tests/test_server_address_selection.gd).
const ServerAddress = preload("res://scripts/ServerAddress.gd")
const PlayerColorsScript = preload("res://scripts/PlayerColors.gd")
var SERVER_ADDRESS: String
var USE_WSS: bool

var players: Dictionary = {}
var starting_level: int = 0
var final_score: int = 0
var final_level: int = 0
var is_dedicated_server: bool = false
var starting_player_number: int = 0
var starting_player_count: int = 2
var local_player_count: int = 1
var touchscreen_enabled: bool = true
var username: String = ""  # display name for leaderboard entries: mirrors Session.user_username (account-owned, read-only)
var room_device_ids: Dictionary = {}
var leaderboard_dir: String = "user://leaderboards"
var leaderboard_limit: int = 25
var leaderboard_cache: Dictionary = {}
# Colour each player slot (0..8) is drawn with, as assigned on the server.
# Defaults to the historic player_number mapping, so an untouched room looks
# exactly like it did before player colours existed. See PlayerColors.gd.
var player_colors: Array = []
# What the last rpc_game_starting carried (empty = server sent no palette, i.e.
# an older build, in which case every slot keeps its default colour). Tests
# assert on it; nothing in the game reads it.
var last_game_start_palette: Array = []

signal connection_failed
signal connection_succeeded
# Client only: a connection that had been up went down (server restart,
# proxy idle-timeout on a backgrounded tab, ...). Distinct from
# connection_failed, which reports a connection attempt that never made it.
signal connection_lost
signal room_created(code)
signal room_joined(player_count, code)
signal room_updated(player_count, starting_level)
signal leaderboard_updated(player_count, entries)
signal local_players_updated(own_count)
signal room_creator_changed(creator_id)
signal account_response(request_id, ok, error, data)
# Room create/join were rejected (reason is "NOT_AUTHENTICATED" for the
# account gate; see rpc_create_failed / rpc_join_failed).
signal create_failed(reason)
signal join_failed(reason)
# A player slot changed colour (server-authoritative, broadcast to the room).
signal player_color_changed(player_number, color)

# The colour slot `player_number` is drawn with, always a valid colour even
# before a room has sent a palette.
func get_player_color(player_number: int) -> int:
	if player_number >= 0 and player_number < player_colors.size():
		var color: int = int(player_colors[player_number])
		if PlayerColorsScript.is_valid(color):
			return color
	return PlayerColorsScript.default_for(player_number)

# Stores a palette from the server, normalised to the full slot count so the
# renderers can index it blindly.
func apply_player_colors(palette: Array) -> void:
	player_colors = PlayerColorsScript.normalize(palette)

# Lets a test watch (and swallow) the colour request without a live peer. The
# production path is the RPC below; nothing sets this at runtime.
var player_color_request_hook: Callable = Callable()

# The lobby's single entry point for "I want my next colour": it asks the server
# and never assumes the change happened — the room hears about it through
# rpc_player_colors, which is what actually repaints the chips.
func request_player_color(player_number: int, color: int) -> void:
	if player_color_request_hook.is_valid():
		player_color_request_hook.call(player_number, color)
		return
	if multiplayer.multiplayer_peer == null:
		return  # not connected: nothing to ask
	rpc_set_player_color.rpc_id(1, player_number, color)

func _ready():
	_parse_port_arg()
	_set_server_address_and_protocol()
	if DisplayServer.get_name() == "headless":
		is_dedicated_server = true
		start_dedicated_server()

	if is_dedicated_server:
		# Only the dedicated server writes leaderboard files; clients request
		# them over the network. The directory may already exist from a
		# previous run (make_dir_absolute returns ERR_FILE_EXISTS then), which
		# is fine and not an error.
		print("[SERVER] Leaderboard dir: ", ProjectSettings.globalize_path(leaderboard_dir))
		if not DirAccess.dir_exists_absolute(leaderboard_dir):
			var dir_err = DirAccess.make_dir_absolute(leaderboard_dir)
			if dir_err != OK:
				printerr("[SERVER] Failed to create leaderboard directory: error code ", dir_err)

	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	# Account responses: the service emits, we address the RPC at the peer.
	Accounts.response_ready.connect(_on_accounts_response)

func _set_server_address_and_protocol():
	# All rules (override -> `local` -> `dev` -> release) live in
	# scripts/ServerAddress.gd and are covered by
	# tests/test_server_address_selection.gd.
	var picked: Dictionary = ServerAddress.resolve(
		_server_override_arg(), OS.has_feature("local"), OS.has_feature("dev"), PORT
	)
	SERVER_ADDRESS = picked["address"]
	USE_WSS = picked["wss"]
	print_verbose("[DEBUG] Using %s server address: %s (USE_WSS=%s)" % [picked["source"], SERVER_ADDRESS, USE_WSS])

# --server=wss://host[:port][/path] (scheme optional). Also read from the
# TANDORA_SERVER_URL environment variable so a test harness can retarget a
# client without rebuilding it. Empty string means "no override".
func _server_override_arg() -> String:
	for arg in _app_args():
		if arg.begins_with("--server="):
			return arg.trim_prefix("--server=")
	return OS.get_environment("TANDORA_SERVER_URL")

func _parse_port_arg() -> void:
	for arg in _app_args():
		if arg.begins_with("--port="):
			var p: int = arg.get_slice("=", 1).to_int()
			if p > 0 and p < 65536:
				port = p

# All app-visible arguments, wherever they sit relative to the "--" separator.
func _app_args() -> Array:
	var out: Array = OS.get_cmdline_args()
	for arg in OS.get_cmdline_user_args():
		if not out.has(arg):
			out.append(arg)
	return out

@rpc("any_peer", "call_remote", "reliable")
func rpc_request_full_sync():
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	print_verbose("[SERVER] rpc_request_full_sync: Peer ", sender, " requested full snapshot")
	RoomManager.send_full_snapshot_to_peer(sender)

func start_dedicated_server():
	var peer = WebSocketMultiplayerPeer.new()
	var error = peer.create_server(port)
	if error != OK:
		printerr("[SERVER] Failed to start WebSocket server on port ", port, ": error code ", error)
		return
	multiplayer.multiplayer_peer = peer
	print_verbose("[SERVER] WebSocket server started on port ", port)
	print("[SERVER] Ready to host at ws://0.0.0.0:", port)

func connect_to_server():
	var peer = WebSocketMultiplayerPeer.new()
	var protocol = "wss" if USE_WSS else "ws"
	var uri = "%s://%s" % [protocol, SERVER_ADDRESS]
	print_verbose("[CLIENT] Attempting to connect to server at:", uri, "(protocol:", protocol, ")")
	var error = peer.create_client(uri)
	if error != OK:
		printerr("[CLIENT] Failed to connect to WebSocket server at ", uri, ": error code ", error)
		return
	multiplayer.multiplayer_peer = peer
	print("[CLIENT] Connecting to WebSocket server at ", uri)

func _physics_process(_delta):
	if is_dedicated_server:
		RoomManager.tick(_delta)

func _on_peer_connected(id):
	print_verbose("[SERVER/CLIENT] Peer connected: ", id, " (is_dedicated_server=", is_dedicated_server, ")")
	if is_dedicated_server:
		players[id] = { "id": id }

func _on_peer_disconnected(id):
	print_verbose("[SERVER/CLIENT] Peer disconnected: ", id, " (is_dedicated_server=", is_dedicated_server, ")")
	if is_dedicated_server:
		_remove_peer_from_room_and_notify(id)
		Accounts.peer_left(id)
	players.erase(id)

# Removes a peer from its room and, if the room was still in the lobby, tells
# the remaining players so their room-panel player list stays in sync and, if
# leadership changed, so the new host's UI updates.
func _remove_peer_from_room_and_notify(peer_id: int) -> void:
	var room = RoomManager.get_room_for_peer(peer_id)
	if room == null:
		return
	var was_started = room.started
	RoomManager.leave_room(peer_id)
	if not was_started and not room.peers.is_empty():
		for other in room.peers:
			rpc_room_updated.rpc_id(other, room.total_players(), room.starting_level,
				room.first_player_number(room.peers.find(other)))
			rpc_creator_changed.rpc_id(other, room.creator)
		broadcast_player_colors(room)

func _on_connected_to_server():
	print_verbose("[CLIENT] Connected to server!")
	print_verbose("[CLIENT] Multiplayer peer info:", multiplayer.multiplayer_peer)
	connection_succeeded.emit()

func _on_connection_failed():
	print_verbose("[CLIENT] Connection failed.")
	print_verbose("[CLIENT] Multiplayer peer info:", multiplayer.multiplayer_peer)
	connection_failed.emit()

# SceneMultiplayer emits this on a client whose established server
# connection dropped. Without this signal the lobby keeps showing
# "Connected to server" forever after a silent proxy timeout, and every
# account/room action fails with NOT_CONNECTED until a page reload.
func _on_server_disconnected():
	if is_dedicated_server:
		return
	print_verbose("[CLIENT] Server connection lost.")
	connection_lost.emit()

func _limit_entries(entries: Array, limit: int) -> Array:
	var limited: Array = []
	for i in range(min(entries.size(), limit)):
		limited.append(entries[i])
	return limited

# Strips control characters and whitespace, then clamps to the max display
# length (16). Returns "" if there's nothing usable left.
func _sanitize_username(value: String) -> String:
	var out := ""
	for i in range(value.length()):
		var cp: int = value.unicode_at(i)
		if cp < 32:
			continue
		if cp >= 0x7F and cp <= 0x9F:
			continue  # DEL + C1 control (can render as tofu)
		if cp >= 0x200B and cp <= 0x200F:
			continue  # zero-width / format
		if cp >= 0x202A and cp <= 0x202E:
			continue  # bidi controls
		if cp >= 0x2060 and cp <= 0x206F:
			continue  # invisible operators
		if cp == 0xFEFF or cp == 0x00AD:
			continue  # BOM / soft hyphen
		if cp >= 0xE000 and cp <= 0xF8FF:
			continue  # private use area
		out += value[i]
	return out.strip_edges().left(16)

func _load_leaderboard_from_disk(player_count: int, limit: int = 5) -> Array:
	if player_count < 1 or player_count > 8:
		return []
	var path = "%s/%d.json" % [leaderboard_dir, player_count]
	var absolute_path = ProjectSettings.globalize_path(path)
	print("[SERVER/CLIENT] Loading leaderboard from ", absolute_path, " (player_count=", player_count, ")")
	if not FileAccess.file_exists(path):
		print("[SERVER/CLIENT] Leaderboard file not found at ", absolute_path)
		return []
	var file = FileAccess.open(path, FileAccess.READ)
	if file == null:
		printerr("[SERVER/CLIENT] Failed to open leaderboard file at ", absolute_path)
		return []
	var text = file.get_as_text()
	file.close()
	if text == "":
		print("[SERVER/CLIENT] Leaderboard file exists but is empty: ", absolute_path)
		return []
	var parsed = JSON.parse_string(text)
	if parsed is Array:
		print("[SERVER/CLIENT] Loaded leaderboard entries from ", absolute_path)
		return _limit_entries(parsed, limit)
	printerr("[SERVER/CLIENT] Leaderboard JSON was not an array: ", absolute_path)
	return []

func save_leaderboard_entry(player_count: int, score: int, level: int, player_numbers: Array, display_name: String = "", timestamp: String = "") -> void:
	if player_count < 1 or player_count > 8:
		return
	display_name = _sanitize_username(display_name)
	if display_name == "":
		# No display name set for the host — don't save an anonymous score.
		print_verbose("[SERVER/CLIENT] Skipping leaderboard save: no username set")
		return
	var path = "%s/%d.json" % [leaderboard_dir, player_count]
	var absolute_path = ProjectSettings.globalize_path(path)
	var entries: Array = []
	if FileAccess.file_exists(path):
		var file = FileAccess.open(path, FileAccess.READ)
		if file != null:
			var text = file.get_as_text()
			file.close()
			if text != "":
				var parsed = JSON.parse_string(text)
				if parsed is Array:
					entries = parsed
	var entry = {
		"score": int(score),
		"level": int(level),
		"timestamp": timestamp if timestamp != "" else Time.get_datetime_string_from_system(false, false),
		"usernames": [display_name],
		"player_numbers": player_numbers
	}
	entries.append(entry)
	entries.sort_custom(func(a, b):
		return a["score"] > b["score"]
	)
	if entries.size() > leaderboard_limit:
		entries.resize(leaderboard_limit)
	var file_out = FileAccess.open(path, FileAccess.WRITE)
	if file_out != null:
		file_out.store_string(JSON.stringify(entries, "  "))
		file_out.close()
		leaderboard_cache[player_count] = entries
		print("[SERVER/CLIENT] Saved leaderboard entry to ", absolute_path, " (player_count=", player_count, ", score=", score, ")")
		if is_dedicated_server:
			for peer_id in players.keys():
				rpc_leaderboard_response.rpc_id(peer_id, player_count, entries)
			leaderboard_updated.emit(player_count, entries)
	else:
		printerr("[SERVER/CLIENT] Failed to write leaderboard file at ", absolute_path)

func get_leaderboard(player_count: int, limit: int = 5) -> Array:
	if player_count < 1 or player_count > 8:
		return []
	if leaderboard_cache.has(player_count):
		return _limit_entries(leaderboard_cache[player_count], limit)
	return _load_leaderboard_from_disk(player_count, limit)

func request_leaderboard(player_count: int, limit: int = 5) -> void:
	if is_dedicated_server:
		var entries = _load_leaderboard_from_disk(player_count, limit)
		leaderboard_cache[player_count] = entries
		leaderboard_updated.emit(player_count, entries)
		return
	if multiplayer.multiplayer_peer == null:
		var entries = _load_leaderboard_from_disk(player_count, limit)
		leaderboard_cache[player_count] = entries
		leaderboard_updated.emit(player_count, entries)
		return
	if multiplayer.is_server():
		var entries = _load_leaderboard_from_disk(player_count, limit)
		leaderboard_cache[player_count] = entries
		leaderboard_updated.emit(player_count, entries)
		return
	rpc_request_leaderboard.rpc_id(1, player_count, limit)

@rpc("any_peer", "call_remote", "reliable")
func rpc_request_leaderboard(player_count: int, limit: int):
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	var entries = _load_leaderboard_from_disk(player_count, limit)
	leaderboard_cache[player_count] = entries
	rpc_leaderboard_response.rpc_id(sender, player_count, entries)

@rpc("authority", "call_remote", "reliable")
func rpc_leaderboard_response(player_count: int, entries: Array):
	leaderboard_cache[player_count] = entries
	leaderboard_updated.emit(player_count, entries)

# ---- ACCOUNT RPCs (see docs/accounts.md) ----
#
# One request/response pair covers all four account "endpoints". The client
# picks an action and passes a request_id it will match the response on.
# Godot RPCs carry no return values, so the answer arrives as a separate
# server->client RPC addressed to the requesting peer.
#
#   action   secret means     success data
#   create   password         {user_id, email, username} (username also
#                             arrives as a dedicated create argument)
#   login    password         {user_id, email, username, token, expires_at}
#   logout   session token    {}
#   validate session token    {user_id, email, username}
#
# error codes (ok=false): INVALID_EMAIL, INVALID_USERNAME, EMAIL_TAKEN,
# INVALID_CREDENTIALS, INVALID_SESSION, RATE_LIMITED, UNKNOWN_ACTION
#
# PROTECTED GAME ACTIONS: creating and joining a room require a valid
# session token (the login response's token) as the session_token argument
# to rpc_create_room / rpc_join_room. The server rejects without a valid
# session with rpc_create_failed("NOT_AUTHENTICATED") or
# rpc_join_failed("NOT_AUTHENTICATED"). The player's display name is taken
# from the ACCOUNT behind the token, never from the client. Everything else
# (start game, player input, leaving) sits behind room membership, which in
# turn sits behind this gate. See docs/accounts.md.

## Room create/join auth: validate the session token (this also slides the
## session's 30-day expiry, so active players stay logged in) and return the
## account username for server-authoritative display names. Invalid token
## -> {"ok": false}.
func _authenticate(token: String) -> Dictionary:
	if token == "":
		return {"ok": false, "data": {}}
	return Accounts.validate_session(token)

@rpc("any_peer", "call_remote", "reliable")
func rpc_account_request(request_id: int, action: String, email: String, secret: String, username: String = ""):
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	print_verbose("[SERVER] rpc_account_request: peer ", sender, " action=", action, " email=", email)
	Accounts.handle_request(sender, request_id, action, email, secret, username)

func _on_accounts_response(sender: int, request_id: int, ok: bool, error: String, data: Dictionary) -> void:
	rpc_account_response.rpc_id(sender, request_id, ok, error, data)

@rpc("authority", "call_remote", "reliable")
func rpc_account_response(request_id: int, ok: bool, error: String, data: Dictionary):
	print_verbose("[CLIENT] account_response: id=", request_id, " ok=", ok, " error=", error)
	account_response.emit(request_id, ok, error, data)

# ---- CLIENT -> SERVER RPCs ----

@rpc("any_peer", "call_remote", "reliable")
func rpc_create_room(level: int, local_count: int = 1, device_id: String = "", session_token: String = ""):
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	# Protected action: only a logged-in account may create a room. The
	# display name is the ACCOUNT's username — what the client claims is
	# irrelevant (the parameter for it no longer even exists).
	var sess: Dictionary = _authenticate(session_token)
	if not bool(sess.get("ok", false)):
		print("[SERVER] rpc_create_room: peer ", sender, " rejected — no valid session")
		rpc_create_failed.rpc_id(sender, "NOT_AUTHENTICATED")
		return
	var account_name := String(sess.get("data", {}).get("username", ""))
	print_verbose("[SERVER] rpc_create_room: Peer ", sender, " creating room with level ", level, " local_players=", local_count, " device_id=", device_id, " username=", account_name)
	var code = RoomManager.create_room(sender, level, local_count, account_name)
	# Store device_id for reconnect logic
	if not room_device_ids.has(code):
		room_device_ids[code] = {}
	room_device_ids[code][device_id] = sender
	print_verbose("[SERVER] rpc_create_room: Created room code: ", code)
	rpc_room_created.rpc_id(sender, code)

@rpc("any_peer", "call_remote", "reliable")
func rpc_join_room(code: String, local_count: int = 1, device_id: String = "", session_token: String = ""):
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	# Protected action: only a logged-in account may join a room. Checked
	# before the device-reconnect logic so a stale token can never ride an
	# old device id into the room. Display name comes from the ACCOUNT.
	var sess: Dictionary = _authenticate(session_token)
	if not bool(sess.get("ok", false)):
		print("[SERVER] rpc_join_room: peer ", sender, " rejected — no valid session")
		rpc_join_failed.rpc_id(sender, "NOT_AUTHENTICATED")
		return
	var account_name := String(sess.get("data", {}).get("username", ""))
	print_verbose("[SERVER] rpc_join_room: Peer ", sender, " trying to join room ", code, " local_players=", local_count, " device_id=", device_id)
	# Reconnect logic: if device_id matches a previous player, reassign
	if room_device_ids.has(code) and room_device_ids[code].has(device_id):
		var old_sender = room_device_ids[code][device_id]
		print_verbose("[SERVER] rpc_join_room: Reconnecting device_id=", device_id, " old_sender=", old_sender, " new_sender=", sender)
		RoomManager.reassign_peer(code, old_sender, sender)
		room_device_ids[code][device_id] = sender
		# Apply the local player count from the reconnecting client.
		RoomManager.update_local_players(sender, local_count)
	else:
		if not room_device_ids.has(code):
			room_device_ids[code] = {}
		room_device_ids[code][device_id] = sender
		RoomManager.join_room(sender, code, local_count, account_name)
	var success = RoomManager.peer_to_room.has(sender)
	print_verbose("[SERVER] rpc_join_room: join_room returned ", success, " for sender=", sender, " code=", code)
	print_verbose("[SERVER] peer_to_room after join: ", RoomManager.peer_to_room)
	if success:
		var room = RoomManager.get_room_for_peer(sender)
		if room == null:
			print_verbose("[SERVER] ERROR: get_room_for_peer returned null for sender=", sender, " code=", code)
		else:
			print_verbose("[SERVER] rpc_join_room: Success - joining peer and notifying room with ", room.total_players(), " player slots")
			# The joiner's first slot is whatever the peers ahead of it left over:
			# the lobby needs it to know which colour chips belong to this player.
			rpc_room_joined.rpc_id(sender, room.total_players(), room.code,
				room.first_player_number(room.peers.find(sender)))
			# notify all peers in room of updated count
			for peer_id in room.peers:
				print_verbose("[SERVER] rpc_join_room: Notifying peer ", peer_id, " of room update")
				rpc_room_updated.rpc_id(peer_id, room.total_players(), room.starting_level,
					room.first_player_number(room.peers.find(peer_id)))
			# The newcomer has never seen the room's colours and the seats just
			# grew, so everyone gets the palette again.
			broadcast_player_colors(room)
	else:
		print_verbose("[SERVER] rpc_join_room: Failed - sending join_failed to peer ", sender)
		rpc_join_failed.rpc_id(sender)

# Client updates how many local players it has while sitting in a room.
@rpc("any_peer", "call_remote", "reliable")
func rpc_update_local_players(local_count: int):
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	print_verbose("[SERVER] rpc_update_local_players: Peer ", sender, " setting local players to ", local_count)
	var new_total = RoomManager.update_local_players(sender, local_count)
	var room = RoomManager.get_room_for_peer(sender)
	if room == null or new_total < 0:
		return
	var own_count = room.local_player_counts.get(sender, 1)
	for peer_id in room.peers:
		# Changing one peer's seat count shifts every slot after it, so each peer
		# is told its own first slot again, not just the new total.
		rpc_room_updated.rpc_id(peer_id, new_total, room.starting_level,
			room.first_player_number(room.peers.find(peer_id)))
	broadcast_player_colors(room)
	rpc_local_players_ack.rpc_id(sender, own_count,
		room.first_player_number(room.peers.find(sender)))

# Client asks the server to move one of ITS OWN player slots to another colour.
# The server validates, records and answers the whole room with the new palette
# (rpc_player_colors), so no client ever assumes the change took effect on its
# own — and a swap stays consistent everywhere.
@rpc("any_peer", "call_remote", "reliable")
func rpc_set_player_color(player_number: int, color: int):
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	RoomManager.set_player_color(sender, player_number, color)

@rpc("any_peer", "call_remote", "reliable")
func rpc_update_level(level: int):
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	var room = RoomManager.get_room_for_peer(sender)
	if room == null or room.creator != sender:
		return
	room.starting_level = level
	for peer_id in room.peers:
		rpc_room_updated.rpc_id(peer_id, room.total_players(), room.starting_level,
			room.first_player_number(room.peers.find(peer_id)))

@rpc("any_peer", "call_remote", "reliable")
func rpc_start_game():
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	print_verbose("[SERVER] rpc_start_game: Peer ", sender, " starting game")
	var room = RoomManager.get_room_for_peer(sender)
	if room == null or room.creator != sender:
		print_verbose("[SERVER] rpc_start_game: FAILED - room null or not creator")
		return
	var success = RoomManager.start_room(room.code)
	if success:
		print_verbose("[SERVER] rpc_start_game: Starting game for ", room.total_players(), " players across ", room.peers.size(), " peers")
		# Ship the room's colour palette with the start so every client paints
		# the board, the previews and the chips with the same colours.
		var palette: Array = room.player_colors.duplicate()
		for i in range(room.peers.size()):
			var first = room.first_player_number(i)
			var local_count = room.local_player_counts.get(room.peers[i], 1)
			print_verbose("[SERVER] rpc_start_game: Sending rpc_game_starting to peer ", room.peers[i], " first_player=", first, " total=", room.total_players(), " local=", local_count)
			rpc_game_starting.rpc_id(room.peers[i], first, room.total_players(), local_count, room.starting_level, palette)

@rpc("any_peer", "call_remote", "reliable")
func rpc_player_input(player_number: int, control: String, pressed: bool):
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	var room = RoomManager.get_room_for_peer(sender)
	if room == null or not room.started:
		return
	if control == "PAUSE":
		# Only a press should toggle. Clients send PAUSE on both press and
		# release (they don't know the current state), so ignore releases.
		if not pressed:
			return
		room.logic.paused = !room.logic.paused
		for peer_id in room.peers:
			rpc_set_paused.rpc_id(peer_id, room.logic.paused)
		return
	room.logic.do_input(player_number, control, pressed)

@rpc("authority", "call_remote", "reliable")
func rpc_set_paused(paused: bool):
	var main = get_tree().current_scene
	if main == null or not main.has_method("set_paused"):
		return
	main.set_paused(paused)

@rpc("any_peer", "call_remote", "reliable")
func rpc_leave_game():
	if not is_dedicated_server:
		print_verbose("[SERVER] rpc_leave_game called but not server, returning")
		return
	var sender = multiplayer.get_remote_sender_id()
	print_verbose("[SERVER] rpc_leave_game: Peer ", sender, " is leaving game")
	_remove_peer_from_room_and_notify(sender)

# Client leaves a room from the lobby.
@rpc("any_peer", "call_remote", "reliable")
func rpc_leave_room():
	if not is_dedicated_server:
		return
	var sender = multiplayer.get_remote_sender_id()
	print_verbose("[SERVER] rpc_leave_room: Peer ", sender, " is leaving room")
	_remove_peer_from_room_and_notify(sender)

# ---- SERVER -> CLIENT RPCs ----

@rpc("authority", "call_remote", "reliable")
func rpc_room_created(code: String):
	print_verbose("[CLIENT] rpc_room_created: Room created with code: ", code)
	room_created.emit(code)

@rpc("authority", "call_remote", "reliable")
func rpc_room_joined(player_count: int, code: String, first_number: int = -1):
	print_verbose("[CLIENT] rpc_room_joined: Joined room ", code, " with ", player_count, " players")
	# -1 = an older server that does not say; keep whatever we already had.
	if first_number >= 0:
		starting_player_number = first_number
	room_joined.emit(player_count, code)

@rpc("authority", "call_remote", "reliable")
func rpc_room_updated(player_count: int, level: int, first_number: int = -1):
	print_verbose("[CLIENT] rpc_room_updated: Room updated - ", player_count, " players, level ", level)
	# Seats shift when somebody ahead of us joins or changes their local count,
	# so the server keeps re-sending our first slot with every update.
	if first_number >= 0:
		starting_player_number = first_number
	room_updated.emit(player_count, level)

# Informs a client whether they are the current room host (after a leadership
# transfer, e.g. the original host left the lobby).
@rpc("authority", "call_remote", "reliable")
func rpc_creator_changed(creator_id: int):
	print_verbose("[CLIENT] rpc_creator_changed: creator is ", creator_id)
	room_creator_changed.emit(creator_id)

# Server-authoritative player colour for one slot. Everything that paints a
# player (lobby chips, board, next-piece previews) reads Network.player_colors,
# so this is the single place a colour change becomes visible.
# The room's whole player-colour palette, sent by the server whenever it moves:
# one palette in one message cannot disagree with the server the way a stream of
# per-slot echoes can (a tap can move two slots, and a roster change moves all
# the seats after it). `changed_slot` is the slot a player actually tapped, so
# the UI can treat that change as the answer to its own request.
@rpc("authority", "call_remote", "reliable")
func rpc_player_colors(palette: Array, changed_slot: int = -1):
	var previous: Array = player_colors.duplicate()
	apply_player_colors(palette)
	if changed_slot >= 0 and changed_slot < player_colors.size():
		player_color_changed.emit(changed_slot, int(player_colors[changed_slot]))
	for i in range(player_colors.size()):
		if i == changed_slot:
			continue
		# Compare against the colour this slot was SHOWING, which is the default
		# when the local palette was still empty — a first palette made of
		# defaults changes nothing and must not light up the whole room.
		var was: int = int(previous[i]) if i < previous.size() else PlayerColorsScript.default_for(i)
		if int(player_colors[i]) != was:
			player_color_changed.emit(i, int(player_colors[i]))

# Server side: hand every peer the room's current palette. Called on roster
# changes (join/leave/local-count), where seats shift and the old palette no
# longer describes who wears what.
func broadcast_player_colors(room) -> void:
	if room == null or not is_dedicated_server:
		return
	var palette: Array = room.player_colors.duplicate()
	for peer_id in room.peers:
		rpc_player_colors.rpc_id(peer_id, palette.duplicate(), -1)

@rpc("authority", "call_remote", "reliable")
func rpc_join_failed(reason: String = ""):
	# reason "" is the pre-auth legacy shape: keep the old behavior.
	if reason == "":
		connection_failed.emit()
		return
	print_verbose("[CLIENT] rpc_join_failed: reason=", reason)
	join_failed.emit(reason)

@rpc("authority", "call_remote", "reliable")
func rpc_create_failed(reason: String):
	print_verbose("[CLIENT] rpc_create_failed: reason=", reason)
	create_failed.emit(reason)

@rpc("authority", "call_remote", "reliable")
func rpc_game_starting(player_number: int, player_count: int, local_count: int, level: int, player_colors_palette: Array = []):
	print_verbose("[CLIENT] rpc_game_starting: I am player ", player_number, " of ", player_count, " at level ", level, " with ", local_count, " local players")
	players[multiplayer.get_unique_id()] = { "player_number": player_number }
	starting_level = level
	starting_player_number = player_number
	starting_player_count = player_count
	local_player_count = local_count
	# The room's colour palette comes with the start so the board, the previews
	# and the chips agree from the very first frame (empty = all defaults).
	last_game_start_palette = player_colors_palette
	apply_player_colors(player_colors_palette)
	get_tree().change_scene_to_file("res://scenes/Main.tscn")

# Server acknowledges the clamped local player count back to the requesting client.
@rpc("authority", "call_remote", "reliable")
func rpc_local_players_ack(own_count: int, first_number: int = -1):
	local_player_count = own_count
	if first_number >= 0:
		starting_player_number = first_number
	local_players_updated.emit(own_count)

@rpc("authority", "call_remote", "unreliable_ordered")
func rpc_sync_state(data: PackedByteArray):
	var main = get_tree().current_scene
	if main == null or not main.has_method("rpc_sync_state"):
		return
	main.rpc_sync_state(data)

@rpc("authority", "call_remote", "reliable")
func rpc_game_over(score: int, level: int):
	print_verbose("[CLIENT] rpc_game_over received with score: ", score, " level: ", level)
	final_score = score
	final_level = level
	var main = get_tree().current_scene
	if main.has_method("trigger_game_over"):
		main.trigger_game_over(score, level)

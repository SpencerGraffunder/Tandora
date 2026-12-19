extends Control

const GameLogicScript = preload("res://scripts/GameLogic.gd")
const Enums = preload("res://scripts/Enums.gd")
const PieceScript = preload("res://scripts/Piece.gd")
const PlayerColorsScript = preload("res://scripts/PlayerColors.gd")
const SoundCuesScript = preload("res://scripts/SoundCues.gd")

@onready var game_board = $GameBoard
@onready var preview_p1 = $VBoxContainer/NextPieceContainer/NextPiecePreviewP1
@onready var preview_p2 = $VBoxContainer/NextPieceContainer/NextPiecePreviewP2
@onready var preview_p3 = $VBoxContainer/NextPieceContainer/NextPiecePreviewP3
@onready var preview_p4 = $VBoxContainer/NextPieceContainer/NextPiecePreviewP4
@onready var preview_p5 = $VBoxContainer/NextPieceContainer/NextPiecePreviewP5
@onready var preview_p6 = $VBoxContainer/NextPieceContainer/NextPiecePreviewP6
@onready var preview_p7 = $VBoxContainer/NextPieceContainer/NextPiecePreviewP7
@onready var preview_p8 = $VBoxContainer/NextPieceContainer/NextPiecePreviewP8
@onready var score_label = $VBoxContainer/StatsContainer/ScoreLabel
@onready var level_label = $VBoxContainer/StatsContainer/LevelLabel
@onready var lines_label = $VBoxContainer/StatsContainer/LinesLabel
@onready var pause_overlay = $PauseOverlay
@onready var player1_area = $Player1Area

var first_player_number: int = 0
var player_count: int = 2         # total players in the game (all clients combined)
var local_player_count: int = 1   # number of players controlled by THIS client
var previews: Array = []

# Per-local-player previous input states for press/release detection
var _prev_input: Array = []

var _last_received_seq: int = -1
var _waiting_for_full_sync: bool = false
var game_over_animation_active: bool = false

# Sound cue state (issue #15): previous synced snapshot the cues diff against,
# and pause-transition tracking for the pause/resume blips.
var _sound_baseline: Dictionary = {}
var _sound_prev_paused: bool = false
var _sound_paused_seen: bool = false


func _ready():
	first_player_number = Network.starting_player_number
	player_count = Network.starting_player_count
	local_player_count = Network.local_player_count
	game_board.init_board(player_count)
	# Guarantee a full, valid palette before the first frame: an older server
	# that does not send one still gets the historic per-player colours.
	Network.apply_player_colors(Network.player_colors)
	
	# Populate the previews array
	previews = [preview_p1, preview_p2, preview_p3, preview_p4, preview_p5, preview_p6, preview_p7, preview_p8]
	
	# Show only previews for active players and initialize them
	for i in range(previews.size()):
		if i < player_count:
			previews[i].visible = true
			previews[i].board_tile_size = game_board.tile_size
		else:
			previews[i].visible = false

	# Keep the previews in sync when the board re-scales later (issue #12:
	# toggling the touch controls changes the board rect, a window resize too).
	# Connected before _update_touch_buttons() so a start with the controls
	# already off picks up the expanded tile size as well.
	game_board.tile_size_changed.connect(_on_board_tile_size_changed)

	# Seed previous input state so no phantom presses fire on the first frame.
	_prev_input.resize(local_player_count)
	for i in range(local_player_count):
		_prev_input[i] = _sample_input(i)

	print_verbose("Main ready, connecting signals")

	$Player1Area/VBoxContainer/TopButtonRow/PauseButton.button_down.connect(_on_pause_pressed)
	$Player1Area/VBoxContainer/TopButtonRow/RotateLeftButton.button_down.connect(func(): _on_button("CCW", true))
	$Player1Area/VBoxContainer/TopButtonRow/RotateRightButton.button_down.connect(func(): _on_button("CW", true))
	$Player1Area/VBoxContainer/BottomButtonRow/LeftButton.button_down.connect(func(): _on_button("LEFT", true))
	$Player1Area/VBoxContainer/BottomButtonRow/LeftButton.button_up.connect(func(): _on_button("LEFT", false))
	$Player1Area/VBoxContainer/BottomButtonRow/RightButton.button_down.connect(func(): _on_button("RIGHT", true))
	$Player1Area/VBoxContainer/BottomButtonRow/RightButton.button_up.connect(func(): _on_button("RIGHT", false))
	$Player1Area/VBoxContainer/BottomButtonRow/DownButton.button_down.connect(func(): _on_button("DOWN", true))
	$Player1Area/VBoxContainer/BottomButtonRow/DownButton.button_up.connect(func(): _on_button("DOWN", false))
	$PauseOverlay/PausePanel/VBoxContainer/ResumeButton.pressed.connect(_on_pause_pressed)
	$PauseOverlay/PausePanel/VBoxContainer/MainMenuButton.pressed.connect(_on_main_menu_pressed)
	
	# Conditionally show/hide touch buttons based on settings
	_update_touch_buttons()

const JOY_DEADZONE: float = 0.2

func _physics_process(_delta):
	# Poll each local player's raw inputs and send press/release transitions.
	for i in range(local_player_count):
		var cur = _sample_input(i)
		var prev = _prev_input[i]
		for control in ["CCW", "CW", "LEFT", "RIGHT", "DOWN", "PAUSE"]:
			if cur[control] and not prev[control]:
				_send_local_input(i, control, true)
			elif not cur[control] and prev[control]:
				# Pause is a toggle handled by the server; it must only fire on
				# press, not on release, or a single keypress would pause and
				# immediately resume.
				if control != "PAUSE":
					_send_local_input(i, control, false)
		_prev_input[i] = cur

# Reads the current raw input state for one local player (index 0..3).
# Player 1 (index 0): q/e/a/s/d + keyboard + joypad device 0
# Player 2 (index 1): u/o/j/k/l + keyboard + joypad device 1
# Players 3-4 (index 2-3): joypad devices 2-3 only
func _sample_input(local_index: int) -> Dictionary:
	var out := {"CCW": false, "CW": false, "LEFT": false, "RIGHT": false, "DOWN": false, "PAUSE": false}

	if local_index == 0:
		out["CCW"] = Input.is_physical_key_pressed(KEY_Q)
		out["CW"] = Input.is_physical_key_pressed(KEY_E)
		out["LEFT"] = Input.is_physical_key_pressed(KEY_A)
		out["RIGHT"] = Input.is_physical_key_pressed(KEY_D)
		out["DOWN"] = Input.is_physical_key_pressed(KEY_S)
		out["PAUSE"] = Input.is_physical_key_pressed(KEY_ESCAPE)
	elif local_index == 1:
		out["CCW"] = Input.is_physical_key_pressed(KEY_U)
		out["CW"] = Input.is_physical_key_pressed(KEY_O)
		out["LEFT"] = Input.is_physical_key_pressed(KEY_J)
		out["RIGHT"] = Input.is_physical_key_pressed(KEY_L)
		out["DOWN"] = Input.is_physical_key_pressed(KEY_K)

	# Local player N uses joypad device N-1 (0-indexed). Same button layout as
	# the original single-player bindings, but scoped to a specific device.
	var device := local_index
	out["CCW"] = out["CCW"] or Input.is_joy_button_pressed(device, JOY_BUTTON_LEFT_SHOULDER) \
		or Input.is_joy_button_pressed(device, JOY_BUTTON_A)
	out["CW"] = out["CW"] or Input.is_joy_button_pressed(device, JOY_BUTTON_RIGHT_SHOULDER) \
		or Input.is_joy_button_pressed(device, JOY_BUTTON_B)
	out["LEFT"] = out["LEFT"] or Input.is_joy_button_pressed(device, JOY_BUTTON_DPAD_LEFT) \
		or Input.get_joy_axis(device, JOY_AXIS_LEFT_X) < -JOY_DEADZONE
	out["RIGHT"] = out["RIGHT"] or Input.is_joy_button_pressed(device, JOY_BUTTON_DPAD_RIGHT) \
		or Input.get_joy_axis(device, JOY_AXIS_LEFT_X) > JOY_DEADZONE
	out["DOWN"] = out["DOWN"] or Input.is_joy_button_pressed(device, JOY_BUTTON_DPAD_DOWN) \
		or Input.get_joy_axis(device, JOY_AXIS_LEFT_Y) > JOY_DEADZONE
	out["PAUSE"] = out["PAUSE"] or Input.is_joy_button_pressed(device, JOY_BUTTON_START)

	return out

# Sends an input event for a local player to the server as its assigned player number.
func _send_local_input(local_index: int, control: String, pressed: bool) -> void:
	var player_number = first_player_number + local_index
	Network.rpc_player_input.rpc_id(1, player_number, control, pressed)

# Touch buttons always drive local player 1 (index 0).
func _on_button(control: String, pressed: bool) -> void:
	_send_local_input(0, control, pressed)

@rpc("authority", "call_remote", "unreliable_ordered")
func rpc_sync_state(data: PackedByteArray):
	var buf := StreamPeerBuffer.new()
	buf.data_array = data
	buf.seek(0)

	var header = buf.get_u8()

	if header == 0x00:
		# Full snapshot — always apply regardless of dirty state
		_apply_full_snapshot(buf)
		_waiting_for_full_sync = false
	elif header == 0x01:
		# Delta packet
		if _waiting_for_full_sync:
			# Dirty — discard until we get a full snapshot
			return
		var seq = buf.get_u16()
		# Check for gap: seq should be exactly last+1, wrapping at 65535
		var expected = (_last_received_seq + 1) & 0xFFFF
		if _last_received_seq != -1 and seq != expected:
			print_verbose("[CLIENT] Sequence gap detected: expected ", expected, " got ", seq, " — requesting full sync")
			_waiting_for_full_sync = true
			Network.rpc_request_full_sync.rpc_id(1)
			return
		_last_received_seq = seq
		_apply_delta(buf)

func _apply_full_snapshot(buf: StreamPeerBuffer) -> void:
	var score = buf.get_u32()
	var level = buf.get_u16()
	var lines = buf.get_u32()
	score_label.text = "Score: " + str(score)
	level_label.text = "Level: " + str(level)
	lines_label.text = "Lines: " + str(lines)

	var num_players = buf.get_u8()
	var players_state = []
	for i in range(num_players):
		players_state.append(_read_player_from_buffer(buf))

	var clearing_line_count = buf.get_u8()
	var clearing_rows = []
	for i in range(clearing_line_count):
		clearing_rows.append({
			"board_index": buf.get_u8(),
			"counter": buf.get_u8()
		})

	var game_over_progress_value = buf.get_u8()
	var game_over_progress = clampf(float(game_over_progress_value) / 255.0, 0.0, 1.0)
	if game_over_progress >= 1.0:
		game_over_animation_active = false
		game_board.set_game_over_animation_progress(1.0)
	else:
		game_over_animation_active = true
		game_board.set_game_over_animation_progress(game_over_progress)

	var cell_count = buf.get_u16()
	# Full snapshot: reset board to all BLANK first, then apply cells
	game_board.reset_board_to_blank()
	for i in range(cell_count):
		var packed = buf.get_u16()
		var row = (packed >> 11) & 0x1F
		var col = (packed >> 5) & 0x3F
		var value = ((packed >> 1) & 0xF) - 1  # decode: subtract 1, BLANK = -1
		game_board.set_cell(row, col, value)

	game_board.set_clearing_rows(clearing_rows)
	_apply_players_state(players_state)
	# Full snapshots only re-arm the sound baseline: after a resync we must
	# not fire a burst of phantom cues for state that already happened.
	_sync_sound_baseline(int(level), game_over_progress > 0.0, clearing_rows, players_state, false)

func _apply_delta(buf: StreamPeerBuffer) -> void:
	var score = buf.get_u32()
	var level = buf.get_u16()
	var lines = buf.get_u32()
	score_label.text = "Score: " + str(score)
	level_label.text = "Level: " + str(level)
	lines_label.text = "Lines: " + str(lines)

	var num_players = buf.get_u8()
	var players_state = []
	for i in range(num_players):
		players_state.append(_read_player_from_buffer(buf))

	var clearing_line_count = buf.get_u8()
	var clearing_rows = []
	for i in range(clearing_line_count):
		clearing_rows.append({
			"board_index": buf.get_u8(),
			"counter": buf.get_u8()
		})

	var game_over_progress_value = buf.get_u8()
	var game_over_progress = clampf(float(game_over_progress_value) / 255.0, 0.0, 1.0)
	if game_over_progress >= 1.0:
		game_over_animation_active = false
		game_board.set_game_over_animation_progress(1.0)
	else:
		game_over_animation_active = true
		game_board.set_game_over_animation_progress(game_over_progress)

	var cell_count = buf.get_u16()
	for i in range(cell_count):
		var packed = buf.get_u16()
		var row = (packed >> 11) & 0x1F
		var col = (packed >> 5) & 0x3F
		var value = ((packed >> 1) & 0xF) - 1  # decode: subtract 1, BLANK = -1
		game_board.set_cell(row, col, value)

	game_board.set_clearing_rows(clearing_rows)
	_apply_players_state(players_state)
	_sync_sound_baseline(int(level), game_over_progress > 0.0, clearing_rows, players_state, true)

# Diff the just-applied state against the previous sync and play the sound
# effects it implies (issue #15). Runs on every peer — the host is in
# room.peers too — so no protocol change is needed for everyone to hear
# the same cues.
func _sync_sound_baseline(level: int, game_over_active: bool, clearing_rows: Array, players_state: Array, play_cues: bool) -> void:
	var cur = SoundCuesScript.snapshot(level, game_over_active, clearing_rows, players_state)
	if play_cues and not _sound_baseline.is_empty():
		for cue in SoundCuesScript.detect(_sound_baseline, cur):
			SoundManager.play_cue(cue)
	_sound_baseline = cur

func _read_player_from_buffer(buf: StreamPeerBuffer) -> Dictionary:
	var pd = {}
	pd.player_number = buf.get_u8()
	pd.piece_type = buf.get_u8()
	if pd.piece_type == 255:
		pd.piece_type = -1
	pd.piece_player = buf.get_u8()
	if pd.piece_player == 255:
		pd.piece_player = -1
	var piece_loc_count = buf.get_u8()
	pd.piece_locs = []
	for i in range(piece_loc_count):
		pd.piece_locs.append([buf.get_u8(), buf.get_u8()])  # col, row
	pd.next_type = buf.get_u8()
	if pd.next_type == 255:
		pd.next_type = -1
	var next_loc_count = buf.get_u8()
	pd.next_locs = []
	for i in range(next_loc_count):
		pd.next_locs.append([buf.get_u8(), buf.get_u8()])  # col, row
	return pd

func _apply_players_state(players_state: Array) -> void:
	for i in range(players_state.size()):
		var pd = players_state[i]
		if pd.next_locs.size() > 0:
			var dummy_piece = PieceScript.new(pd.next_type, pd.player_number, 0, player_count)
			for j in range(pd.next_locs.size()):
				dummy_piece.locations[j] = Vector2i(pd.next_locs[j][0], pd.next_locs[j][1])
			dummy_piece.color_index = _piece_color_for_slot(i)
			if i < previews.size():
				previews[i].set_piece(dummy_piece, i, player_count)
	game_board.set_active_pieces(players_state)
	# The board draws the pieces it was just given, so colour them the same way
	# before the redraw (single player keeps colouring by piece type).
	if player_count > 1:
		for entry in game_board.game_state["players"]:
			if entry["active_piece"] != null:
				entry["active_piece"].color_index = _piece_color_for_slot(entry["player_number"])
	game_board.queue_redraw()

# Colour the preview/active piece of one board slot should use, or -1 to keep
# the historic mapping (piece type in single player).
func _piece_color_for_slot(player_number: int) -> int:
	if player_count <= 1:
		return -1
	return Network.get_player_color(player_number)

func _on_pause_pressed():
	_send_local_input(0, "PAUSE", true)

func set_paused(p: bool) -> void:
	# Blip only on an actual transition, and skip the first call that just
	# establishes the initial state (issue #15).
	if _sound_paused_seen and p != _sound_prev_paused:
		SoundManager.play("pause" if p else "resume")
	_sound_prev_paused = p
	_sound_paused_seen = true
	pause_overlay.visible = p
	$Player1Area/VBoxContainer/TopButtonRow/PauseButton.disabled = p
	$Player1Area/VBoxContainer/TopButtonRow/RotateLeftButton.disabled = p
	$Player1Area/VBoxContainer/TopButtonRow/RotateRightButton.disabled = p
	$Player1Area/VBoxContainer/BottomButtonRow/LeftButton.disabled = p
	$Player1Area/VBoxContainer/BottomButtonRow/DownButton.disabled = p
	$Player1Area/VBoxContainer/BottomButtonRow/RightButton.disabled = p

func _on_main_menu_pressed():
	print_verbose("[CLIENT Main] _on_main_menu_pressed: Calling rpc_leave_game on server and returning to Lobby scene")
	Network.rpc_leave_game.rpc_id(1)
	get_tree().change_scene_to_file("res://scenes/Lobby.tscn")

@rpc("authority", "call_local", "reliable")
func trigger_game_over(score: int, level: int):
	print_verbose("[CLIENT Main] trigger_game_over: score=", score, " level=", level, " - finishing game-over animation")
	Network.final_score = score
	Network.final_level = level
	game_over_animation_active = false
	game_board.set_game_over_animation_progress(1.0)
	get_tree().change_scene_to_file("res://scenes/GameOver.tscn")

func _notification(what):
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		get_tree().quit()

func _on_board_tile_size_changed() -> void:
	for preview in previews:
		preview.board_tile_size = game_board.tile_size
		preview.queue_redraw()

func _update_touch_buttons():
	var show_touch_buttons := Network.touchscreen_enabled
	# Issue #13 (2026-12-18): with the on-screen controls OFF the player still
	# needs to reach Pause. Keep the area, but collapse it to a full-width,
	# very low strip holding ONLY the same pause icon; the control buttons go.
	player1_area.visible = true
	var top_row := $Player1Area/VBoxContainer/TopButtonRow
	var bottom_row := $Player1Area/VBoxContainer/BottomButtonRow
	var pause_btn := top_row.get_node("PauseButton") as TextureButton
	top_row.get_node("RotateLeftButton").visible = show_touch_buttons
	top_row.get_node("RotateRightButton").visible = show_touch_buttons
	bottom_row.visible = show_touch_buttons
	if show_touch_buttons:
		player1_area.anchor_top = 0.6
		player1_area.anchor_bottom = 0.9
		pause_btn.stretch_mode = TextureButton.STRETCH_KEEP_CENTERED
		pause_btn.ignore_texture_size = false
	else:
		player1_area.anchor_top = 0.94
		player1_area.anchor_bottom = 1.0
		# Same icon, letterboxed into the thin strip instead of forcing it
		# taller than the strip (ignore_texture_size lets the button shrink).
		pause_btn.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		pause_btn.ignore_texture_size = true
	# Issue #12: with the touch controls off, the board reclaims the space they
	# vacated — but it stops at the top of the compact pause strip (0.94) so
	# Pause stays reachable (issue #13). The resize fires GameBoard.relayout(),
	# which re-fits the grid (centered min fit), so it expands as much as fits
	# and is width-limited.
	game_board.set_anchor(SIDE_BOTTOM, 0.6 if show_touch_buttons else 0.94)

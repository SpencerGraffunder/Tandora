extends Node
## Issue #14 contract test: the lobby's How to Play popup must show real
## instructions instead of an empty panel, and the "?" / "X" buttons must open
## and close it. The claims on screen are pinned to behaviour measured from the
## code that implements it (GameLogic.SCORING_VALUES, the level thresholds as
## actually reached by clear_lines(), the fall-delay table, GameState's board
## width), so the copy cannot drift away from the game unnoticed.
##
## Run headless (no server needed):
##   godot --headless res://tests/test_how_to_play.tscn
## Exits 0 on success, 1 on any failure.

const GameLogicScript = preload("res://scripts/GameLogic.gd")
const GameStateScript = preload("res://scripts/GameState.gd")

# The portrait design size the popup was laid out for (project.godot).
const VIEWPORT_SIZE := Vector2(540.0, 960.0)

const TITLE_PATH := "HowToPlayPanel/VBoxContainer/TitleLabel"
const CONTENT_PATH := "HowToPlayPanel/VBoxContainer/ContentLabel"

# Facts the popup must state, matched case-insensitively against the text.
const REQUIRED_TERMS: Array[String] = [
	"A/D", "S soft drop", "Q/E", "Esc",   # player 1 keyboard + pause
	"J/L", "K soft drop", "U/O",          # player 2 keyboard
	"controller",                          # controller section
	"40", "100", "300", "1200",            # scoring line
	"level",                               # levels are explained
	"room code",                           # lobby section
	"4 columns",                           # board growth
	"mid-air",                             # how a game actually ends
]

var failures := 0

func _check(ok: bool, label: String) -> void:
	if not ok:
		failures += 1
		printerr("CHECK FAILED: " + label)

# How many single-row clears it really takes to gain the first level, driving
# GameLogic.clear_lines() itself rather than re-deriving its formula here.
func _rows_to_first_level(player_count: int, starting_level: int) -> int:
	var logic = GameLogicScript.new()
	logic.reset(player_count, starting_level)
	var start_level: int = logic.state.current_level
	for i in range(1, 501):
		logic.clearing_lines = [{ "player_number": 0, "board_index": logic.state.board.size() - 1, "counter": 1 }]
		logic.clear_lines()
		if logic.state.current_level > start_level:
			return i
	return -1

func _ready() -> void:
	var net := get_node("/root/Network")
	# Lobby._ready() bails out on a dedicated server, and a headless run IS one
	# (Network keys off DisplayServer.get_name()). Pretend to be a client so the
	# real signal wiring runs, then restore the flag.
	net.is_dedicated_server = false

	var lobby: Control = load("res://scenes/Lobby.tscn").instantiate()
	add_child(lobby)
	# Headless has no real window, so drive the design size explicitly — the
	# popup is anchored to the viewport, and that is the box the text must fit.
	# Deferred: Control warns when a plain size write is undone by the layout.
	lobby.set_deferred("size", VIEWPORT_SIZE)
	for _i in range(4):
		await get_tree().process_frame
	net.is_dedicated_server = true

	var panel: Control = lobby.get_node("HowToPlayPanel")
	var open_button: Button = lobby.get_node("HowToPlayButton")
	var close_button: Button = lobby.get_node("HowToPlayPanel/CloseButton")
	var title: Label = lobby.get_node(TITLE_PATH)
	var content: RichTextLabel = lobby.get_node(CONTENT_PATH)

	# --- wiring -------------------------------------------------------------
	_check(not panel.visible, "popup starts hidden")
	open_button.pressed.emit()
	_check(panel.visible, "'?' button opens the popup")
	close_button.pressed.emit()
	_check(not panel.visible, "'X' button closes the popup")
	open_button.pressed.emit()
	_check(panel.visible, "popup reopens after being closed")
	# Let the container lay out the now-visible text block before measuring it.
	for _i in range(4):
		await get_tree().process_frame
	_check(close_button.position.x < 130.0 and close_button.position.y < 110.0,
		"close button stays in the top-left corner")

	# --- it is actually filled in ------------------------------------------
	var text: String = content.get_parsed_text().strip_edges()
	_check(title.text.strip_edges() == "How to Play", "popup has a title")
	_check(text.length() > 300,
		"popup has real content, not a placeholder (got %d chars)" % text.length())
	var lowered := text.to_lower()
	for term in REQUIRED_TERMS:
		_check(lowered.find(term.to_lower()) >= 0, "popup mentions '%s'" % term)
	_check(not text.contains("[b]"), "no raw bbcode leaks into the rendered text")

	# --- the claims match the code that implements them ---------------------
	_check(GameLogicScript.SCORING_VALUES[1] == 40, "SCORING_VALUES 1 row is still 40")
	_check(GameLogicScript.SCORING_VALUES[4] == 1200, "SCORING_VALUES 4 rows is still 1200")
	# Level thresholds, measured: 10 * (min(player_count, 3) + 2 * level) for
	# the first level-up, then 10 * min(3, player_count) per level after that.
	_check(_rows_to_first_level(1, 0) == 10, "1 player levels up after 10 rows")
	_check(_rows_to_first_level(2, 0) == 20, "2 players level up after 20 rows")
	_check(_rows_to_first_level(3, 0) == 30, "3 players level up after 30 rows")
	_check(_rows_to_first_level(8, 0) == 30, "8 players level up after 30 rows")
	_check(text.contains("30"), "popup states the 30-row level-up")
	# Fall speed still spans 48 frames (level 0) down to 1 (fastest tier).
	_check(GameLogicScript.FALL_DELAY_VALUES[0] == 48, "level 0 fall delay is 48 frames")
	_check(GameLogicScript.FALL_DELAY_VALUES.values().min() == 1,
		"fastest fall delay is 1 frame")
	# Board growth: GameState.init uses (4 * player_count) + 6.
	var gs = GameStateScript.new()
	gs.init(3, 0)
	_check(gs.board_width == (4 * 3) + 6, "board really grows 4 columns per player")

	# --- it fits the popup it lives in --------------------------------------
	# Read the computed rects (raw offsets say nothing once anchors resolve) so
	# the basic rules never need scrolling to read on the portrait viewport.
	var text_block: Control = lobby.get_node("HowToPlayPanel/VBoxContainer")
	var available_width: float = text_block.size.x
	var content_height: float = content.get_content_height()
	var visible_height: float = text_block.size.y - title.size.y - 28.0
	_check(available_width > 380.0, "content gets a usable width (got %.0f)" % available_width)
	_check(content_height <= visible_height,
		"all text fits without scrolling (content %.0f vs %.0f available)"
		% [content_height, visible_height])
	_check(text_block.position.y > 0.0 and text_block.position.y + text_block.size.y < VIEWPORT_SIZE.y,
		"text block stays inside the screen")

	if failures:
		printerr("test_how_to_play: %d CHECK(S) FAILED" % failures)
	else:
		print("test_how_to_play: ALL CHECKS PASSED")
	get_tree().quit(1 if failures else 0)

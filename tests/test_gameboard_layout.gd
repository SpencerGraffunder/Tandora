extends SceneTree

# Headless unit test for GameBoard layout math (issue #12): expanding the board
# when the touch controls are hidden. Pure math, no scene/autoloads.
# Run: godot --headless -s tests/test_gameboard_layout.gd
# NOTE: quit() in a SceneTree _init schedules an exit but does not halt _init,
# so failures are accumulated and the exit code is decided once, at the end.

const ROWS = 20  # Enums.VISIBLE_ROWS

var _failures = 0

func _fail(msg: String) -> void:
	_failures += 1
	print("LAYOUT TEST FAILED: " + msg)

func _init() -> void:
	var bs = load("res://scripts/GameBoard.gd")
	var cols = 10  # 4 * 1 + 6, single player

	# Formula + box-fitting + centering on a portrait box.
	var portrait = Vector2(400.0, 800.0)
	var lay_p = bs.compute_tile_layout(portrait, cols)
	var ts_p: float = lay_p["tile_size"]
	if not is_equal_approx(ts_p, minf(portrait.x / cols, portrait.y / ROWS)):
		_fail("portrait tile_size != min(w/cols, h/rows)")
	if ts_p * cols > portrait.x + 0.001 or ts_p * ROWS > portrait.y + 0.001:
		_fail("portrait grid overflows box")
	var off_v: Vector2 = lay_p["offset"]
	if not is_equal_approx(off_v.x, (portrait.x - ts_p * cols) / 2.0):
		_fail("offset does not center X")
	if not is_equal_approx(off_v.y, (portrait.y - ts_p * ROWS) / 2.0):
		_fail("offset does not center Y")

	# A narrow box (relative to the 20-row grid) is width-limited, exactly what the
	# issue's "probably limited by width" note describes for the fitting dimension.
	var narrow = Vector2(300.0, 800.0)
	var ts_w: float = bs.compute_tile_layout(narrow, cols)["tile_size"]
	if not is_equal_approx(ts_w, narrow.x / cols):
		_fail("narrow box not width-limited (expected w/cols)")
	if ts_w >= narrow.y / ROWS:
		_fail("narrow box width-limit not binding (expected w/cols < h/rows)")

	# Core of issue #12: when the touch controls hide, the board band gets TALLER
	# (bottom anchor 0.6 -> 1.0). The tile size must grow to reclaim the space and
	# must never shrink.
	var w = 800.0
	var band_on = Vector2(w, 0.5 * w)   # board band while touch controls are shown
	var band_off = Vector2(w, 0.9 * w)  # same width, taller band when controls are off
	var ts_on: float = bs.compute_tile_layout(band_on, cols)["tile_size"]
	var ts_off: float = bs.compute_tile_layout(band_off, cols)["tile_size"]
	if not ts_off > ts_on + 0.0001:
		_fail("board did not expand when controls turned off (tile size must grow)")
	if ts_off * cols > band_off.x + 0.001 or ts_off * ROWS > band_off.y + 0.001:
		_fail("expanded board overflows the taller band")

	# Integration on a real GameBoard instance: re-scaling on rect change must
	# notify dependents exactly once per actual size move (this is the signal
	# Main connects so the next-piece previews follow the new tile size).
	var board = bs.new()
	var emissions: Array = []
	board.tile_size_changed.connect(func() -> void: emissions.append(board.tile_size))
	board.size = Vector2(390.0, 844.0 * 0.5)  # phone portrait, touch controls ON
	board.init_board(1)
	var tile_on_i: float = board.tile_size
	if emissions.size() != 0:
		_fail("init_board emitted tile_size_changed (expected silent init)")
	board.size = Vector2(390.0, 844.0 * 0.9)  # touch OFF: bottom anchor 0.6 -> 1.0
	board.relayout()
	if not board.tile_size > tile_on_i + 0.0001:
		_fail("instance did not grow tiles after rect expansion")
	if emissions.size() != 1:
		_fail("expected exactly 1 tile_size_changed after expansion, got %d" % emissions.size())
	if not is_equal_approx(board.offset.x, (board.size.x - board.tile_size * cols) / 2.0):
		_fail("expanded grid not centered horizontally")
	if not is_equal_approx(board.offset.y, (board.size.y - board.tile_size * ROWS) / 2.0):
		_fail("expanded grid not centered vertically")
	board.relayout()  # unchanged rect: must not emit again
	if emissions.size() != 1:
		_fail("duplicate tile_size_changed on unchanged rect")
	board.free()

	# Multiplayer column count is still respected after a resize.
	var mp = bs.new()
	mp.size = Vector2(844.0, 390.0 * 0.5)
	mp.init_board(2)  # 14 cols
	mp.size = Vector2(844.0, 390.0 * 0.9)
	mp.relayout()
	if not is_equal_approx(mp.tile_size, minf(mp.size.x / 14.0, mp.size.y / ROWS)):
		_fail("multiplayer tile size wrong after resize (cols must stay 14)")
	if not is_equal_approx(mp.offset.x, (mp.size.x - mp.tile_size * 14.0) / 2.0):
		_fail("multiplayer grid not centered after resize")
	mp.free()

	if _failures == 0:
		print("gameboard layout test passed")
		quit(0)
	else:
		print("%d layout check(s) FAILED" % _failures)
		quit(1)

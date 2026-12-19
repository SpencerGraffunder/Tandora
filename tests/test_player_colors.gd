extends SceneTree

# Headless unit tests for player colours (issue #16): the tap-cycle rule, the
# default palette, and the invariant that the colour model really IS the tile
# art the game already paints players with (so the feature extends the existing
# colour system instead of running a second one next to it).
# Run: godot --headless -s tests/test_player_colors.gd  -- --port=<stray port>
#
# Each group runs through _run() so a script error in one group is recorded as a
# failure instead of silently skipping the groups after it (a -s script that
# merely reaches its quit(0) must never be able to report success).

const PC = preload("res://scripts/PlayerColors.gd")

var _failures = 0
var _started := false

func _fail(msg: String) -> void:
	_failures += 1
	print("COLORS TEST FAILED: " + msg)

func _ok(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)

# A runtime error inside `method` aborts only that awaited coroutine, so the
# group is reported and the run continues to the final verdict.
func _run(group: String, method: String) -> void:
	var before: int = _failures
	await call(method)
	if _failures > before:
		print("COLORS TEST: group '%s' had %d failure(s)" % [group, _failures - before])

# Driven from _process rather than _init: awaiting inside a MainLoop _init never
# resumes, because frames do not tick until it returns.
func _process(_delta: float) -> bool:
	if not _started:
		_started = true
		_run_suite()
	return false

func _run_suite() -> void:
	await _run("defaults", "_default_palette_matches_the_old_renderer")
	await _run("range", "_colour_range_and_texture_mapping")
	await _run("cycle", "_tap_cycle_rule")
	await _run("others", "_other_players_colours")
	await _run("normalize", "_palette_normalising")
	await _run("art", "_tile_art_is_distinct")

	if _failures == 0:
		print("PLAYERCOLORS_TEST PASSED")
	else:
		print("PLAYERCOLORS_TEST FAILED (%d)" % _failures)
	quit(1 if _failures else 0)

# The default colour for a slot must be exactly what GameBoard.get_tile_texture
# and NextPiecePreview used before player colours existed, or every existing
# room changes look on upgrade.
func _default_palette_matches_the_old_renderer() -> void:
	for p in range(8):
		_ok(PC.default_for(p) == p, "default colour of slot %d is %d (got %d)" % [p, p, PC.default_for(p)])
		# GameBoard: tile_textures[player_number + 2]; tile_textures[i+1] is
		# tile_%d.png at index i, so colour c is drawn from tile_(c+1).png.
		_ok(PC.texture_index(PC.default_for(p)) == p + PC.TEXTURE_OFFSET,
			"texture index of slot %d keeps the +2 renderer offset" % p)
		_ok(PC.tile_asset_index(PC.default_for(p)) == p + 3,
			"loaded-texture slot of colour %d is %d" % [p, p + 3])
	# Beyond the colour count it wraps instead of pointing at a missing tile.
	_ok(PC.default_for(9) == 0, "slot 9 wraps to colour 0")
	_ok(PC.default_for(-1) == PC.COUNT - 1, "negative slot wraps, never crashes")

func _colour_range_and_texture_mapping() -> void:
	_ok(PC.COUNT == 9, "there are 9 selectable colours (tile_1..tile_9)")
	_ok(PC.SLOTS == 8, "a room has 8 player slots")
	for c in range(PC.COUNT):
		_ok(PC.is_valid(c), "colour %d is valid" % c)
		_ok(PC.texture_path(c) == "res://assets/tile_%d.png" % (c + 1),
			"colour %d maps to tile_%d.png" % [c, c + 1])
	_ok(not PC.is_valid(-1), "colour -1 (unset) is not valid")
	_ok(not PC.is_valid(PC.COUNT), "colour COUNT is out of range")

# The heart of the issue: a tap always moves to the next colour nobody else
# wears, wraps around the palette, and never lands on the colour you have.
func _tap_cycle_rule() -> void:
	_ok(PC.next_available(0, []) == 1, "alone, a tap goes to the next colour")
	_ok(PC.next_available(4, [5]) == 6, "taken colours are skipped")
	_ok(PC.next_available(8, []) == 0, "the cycle wraps at the end of the palette")
	_ok(PC.next_available(0, [1, 2]) == 3, "several taken colours are skipped in order")
	# Cycling a solo player visits every colour exactly once and returns home.
	var seen := {}
	var color := 0
	for i in range(PC.COUNT):
		color = PC.next_available(color, [])
		_ok(not seen.has(color), "cycle revisits colour %d" % color)
		_ok(color != 0 or i == PC.COUNT - 1, "cycle returns to the start only at the end")
		seen[color] = true
	_ok(seen.size() == PC.COUNT, "a full cycle visits all %d colours" % PC.COUNT)
	# Degenerate case: everything claimed — a tap still changes something.
	var all: Array = []
	for c in range(PC.COUNT):
		all.append(c)
	_ok(PC.next_available(2, all) == 3, "with every colour taken, still advances")

func _other_players_colours() -> void:
	var palette: Array = [0, 1, 2, 3, 4, 5, 6, 7]
	_ok(PC.colors_of_others(palette, 0) == [1, 2, 3, 4, 5, 6, 7],
		"others excludes my own slot")
	_ok(PC.colors_of_others(palette, 7) == [0, 1, 2, 3, 4, 5, 6],
		"others works for the last slot")
	_ok(PC.colors_of_others([], 0) == [], "no palette yet means no colours taken")

func _palette_normalising() -> void:
	var full: Array = PC.normalize([])
	_ok(full.size() == PC.SLOTS, "a normalised palette always has %d slots" % PC.SLOTS)
	for i in range(PC.SLOTS):
		_ok(full[i] == PC.default_for(i), "empty palette yields slot %d's default" % i)
	var partial: Array = PC.normalize([4])
	_ok(partial[0] == 4, "a chosen colour survives normalising")
	_ok(partial[1] == PC.default_for(1), "missing entries fall back to defaults")
	var junk: Array = PC.normalize([99, -3, 2])
	_ok(junk[0] == PC.default_for(0), "out-of-range colour is replaced by the default")
	_ok(junk[1] == PC.default_for(1), "negative colour is replaced by the default")
	_ok(junk[2] == 2, "valid entries after junk are kept")
	for value in junk:
		_ok(PC.is_valid(value), "normalised palette never holds an invalid colour")

# A player colour is only worth having if the tiles are actually distinguishable
# — and tile_0.png is the game-over overlay, not a colour, so it must not be
# reachable from the palette.
func _tile_art_is_distinct() -> void:
	var seen := {}
	for c in range(PC.COUNT):
		var path: String = PC.texture_path(c)
		var img := Image.new()
		if img.load_png_from_buffer(_read_file(path)) != OK:
			_fail("could not read %s" % path)
			continue
		var fingerprint := img.get_size()
		var digest: int = hash(img.get_data())
		if seen.has(digest):
			_fail("colours %d and %d are the same picture" % [seen[digest], c])
		seen[digest] = c
	_ok(seen.size() == PC.COUNT, "all %d colour tiles are distinct pictures" % PC.COUNT)
	var over := Image.new()
	if over.load_png_from_buffer(_read_file("res://assets/tile_0.png")) == OK:
		_ok(not seen.has(hash(over.get_data())),
			"the game-over tile is not one of the player colours")

func _read_file(path: String) -> PackedByteArray:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var bytes := f.get_buffer(f.get_length())
	f.close()
	return bytes

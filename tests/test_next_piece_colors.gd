extends Node
## Contract test for the next-piece preview colour mapping (regression 2026-12-20).
##
## The bug: NextPiecePreview looked up the CHOSEN player colour raw in its
## texture table, whose keys are offset by PlayerColors.TEXTURE_OFFSET. P1
## (red = colour 0) therefore drew backgroundblock.bmp — the background — and
## every other player sat two colours early. The board renderer never had this
## bug because GameBoard.get_tile_texture() applies the offset.
##
## Headless-safe: asserts texture IDENTITY (image content) rather than drawn
## pixels, and pins the user-visible promise directly — P1's preview is RED.
##
## Run headless (no server needed):
##   godot --headless res://tests/test_next_piece_colors.tscn
## Exits 0 on success, 1 on any failure.

const PlayerColorsScript = preload("res://scripts/PlayerColors.gd")
const PreviewScene := preload("res://scripts/NextPiecePreview.gd")
const GameBoardScript := preload("res://scripts/GameBoard.gd")
const PieceScript := preload("res://scripts/Piece.gd")

var failures: int = 0


func _check(label: String, cond: bool) -> void:
	if cond:
		print("  ok  - ", label)
	else:
		failures += 1
		printerr("  FAIL - ", label)


func _mean(tex: Texture2D) -> Vector3:
	var img: Image = tex.get_image()
	if img == null:
		return Vector3(-1, -1, -1)
	img = img.duplicate()
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var sum := Vector3.ZERO
	var n := 0
	for y in range(0, img.get_height(), 2):
		for x in range(0, img.get_width(), 2):
			var c := img.get_pixel(x, y)
			sum += Vector3(c.r, c.g, c.b)
			n += 1
	if n == 0:
		return Vector3(-1, -1, -1)
	return sum / float(n)


func _textures_match(a: Texture2D, b: Texture2D) -> bool:
	if a == null or b == null:
		return false
	return _mean(a).distance_to(_mean(b)) < 0.02


func _ready() -> void:
	# A live preview node gives us its REAL texture table (the one _draw uses).
	var preview: Control = PreviewScene.new()
	add_child(preview)
	var board: Node = GameBoardScript.new()
	add_child(board)
	await get_tree().process_frame

	var background: Texture2D = preview.tile_textures.get(0)

	# 1) Every chosen colour routes through the shared +2 offset, to the same
	#    tile the board paints that player with.
	for color in range(PlayerColorsScript.COUNT):
		var piece: RefCounted = PieceScript.new(0, 0, 5, 4)
		piece.color_index = color
		piece.player_number = 0
		preview.piece = piece
		preview.player_count = 4
		var idx: int = preview._texture_index()
		_check("colour %d maps to board texture index" % color,
			idx == PlayerColorsScript.texture_index(color))
		var got: Texture2D = preview.tile_textures.get(idx)
		var expected: Texture2D = board.tile_textures.get(PlayerColorsScript.texture_index(color))
		_check("colour %d draws the same tile as the board" % color,
			_textures_match(got, expected))
		_check("colour %d is not the background block" % color,
			not _textures_match(got, background))

	# 2) The headline promise: P1's preview is red (red channel dominant).
	#    Also pin WHY the old code failed: key 0 of the table IS the
	#    background block, so any raw-colour lookup is visibly broken.
	_check("raw colour lookup would draw the background block (bug witness)",
		_textures_match(preview.tile_textures.get(0), background))
	var p1: RefCounted = PieceScript.new(0, 0, 5, 4)
	p1.color_index = PlayerColorsScript.default_for(0)
	p1.player_number = 0
	preview.piece = p1
	preview.player_count = 4
	var p1_tex: Texture2D = preview.tile_textures.get(preview._texture_index())
	var m := _mean(p1_tex)
	_check("P1 preview reads RED (r=%.2f g=%.2f b=%.2f)" % [m.x, m.y, m.z],
		m.x > m.y and m.x > m.z)

	# 3) Historic fallbacks (no chosen colour) keep the same mapping.
	var legacy: RefCounted = PieceScript.new(0, 3, 5, 4)
	legacy.color_index = -1
	legacy.player_number = 3
	preview.piece = legacy
	preview.player_count = 4
	_check("multiplayer fallback uses player number + offset",
		preview._texture_index() == PlayerColorsScript.default_for(3) + PlayerColorsScript.TEXTURE_OFFSET)
	preview.player_count = 1
	legacy.tile_type = 2
	_check("single-player fallback uses tile type + offset",
		preview._texture_index() == 2 + PlayerColorsScript.TEXTURE_OFFSET)

	if failures == 0:
		print("NEXT_PIECE_COLOR_TEST PASSED")
		get_tree().quit(0)
	else:
		printerr("NEXT_PIECE_COLOR_TEST FAILED (%d)" % failures)
		get_tree().quit(1)

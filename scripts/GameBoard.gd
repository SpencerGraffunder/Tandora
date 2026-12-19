extends ColorRect

const Enums = preload("res://scripts/Enums.gd")
const PieceScript = preload("res://scripts/Piece.gd")

var cols: int
var tile_size: float
var board: Array = []
var tile_textures: Dictionary = {}
var offset: Vector2
var game_state = null
var clearing_rows: Array = []
var game_over_progress: float = 0.0

signal tile_size_changed

## Pure layout math: given the board's pixel box and column count, return the
## tile size that fits the grid and the offset that centers it. Static so it can
## be unit-tested headless without a scene or autoloads.
static func compute_tile_layout(box: Vector2, cols: int) -> Dictionary:
	var ts = minf(box.x / cols, box.y / Enums.VISIBLE_ROWS)
	var off = Vector2((box.x - ts * cols) / 2.0, (box.y - ts * Enums.VISIBLE_ROWS) / 2.0)
	return {"tile_size": ts, "offset": off}

func init_board(player_count: int):
	cols = (4 * player_count) + 6
	var layout = compute_tile_layout(size, cols)
	tile_size = layout["tile_size"]
	offset = layout["offset"]
	board = []
	for r in range(Enums.TOTAL_ROWS):
		var row = []
		for c in range(cols):
			row.append(Enums.TileType.BLANK)
		board.append(row)
	queue_redraw()

## Recompute tile_size/offset for the board's current size. Runs on
## NOTIFICATION_RESIZED so the board re-fits when the touch controls hide and
## the bottom anchor (and thus the board rect) changes (issue #12).
func relayout() -> void:
	if cols == 0:
		return
	var prev := tile_size
	var layout = compute_tile_layout(size, cols)
	tile_size = layout["tile_size"]
	offset = layout["offset"]
	if tile_size != prev:
		tile_size_changed.emit()
	queue_redraw()

func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		relayout()

func _ready():
	load_textures()
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST

func load_textures():
	tile_textures[0] = load("res://assets/backgroundblock.bmp")
	for i in range(10):
		var image = load("res://assets/tile_%d.png" % i)
		if image != null:
			var tex = ImageTexture.create_from_image(image.get_image())
			tile_textures[i + 1] = tex

func get_tile_texture(player_or_tile_value: int, player_count: int):
	"""Get the appropriate texture for a tile or piece based on game mode.
	
	Args:
		player_or_tile_value: Player number (multiplayer) or tile_type (singleplayer)
		player_count: Number of players in the game
	
	Returns:
		The texture for the given value, or background texture if not found
	"""
	if player_count > 1:
		# Multiplayer: use player number offset by 2
		var texture_index = player_or_tile_value + 2
		return tile_textures.get(texture_index, tile_textures[0])
	else:
		# Singleplayer: use tile_type directly
		return tile_textures.get(player_or_tile_value + 2, tile_textures[0])

func set_clearing_rows(lines: Array) -> void:
	clearing_rows = []
	for line in lines:
		if line is Dictionary and line.has("board_index"):
			clearing_rows.append({
				"board_index": int(line.board_index),
				"counter": int(line.counter)
			})
	queue_redraw()

func get_row_fade_alpha(board_row: int) -> float:
	for line in clearing_rows:
		if int(line.board_index) == board_row:
			var counter = max(0, int(line.counter))
			if counter <= 0:
				return 0.15
			return clamp(lerp(0.15, 1.0, counter / 20.0), 0.15, 1.0)
	return 1.0

func set_game_over_animation_progress(progress: float) -> void:
	game_over_progress = clamp(progress, 0.0, 1.0)
	queue_redraw()

func get_revealed_row_count(progress: float) -> int:
	if board.is_empty():
		return 0
	return int(clamp(progress * board.size(), 0.0, board.size()))

func _draw():
	if game_state == null:
		return
	var revealed_rows = get_revealed_row_count(game_over_progress)
	var game_over_tex = tile_textures.get(1, tile_textures[0])
	for r in range(board.size()):
		for c in range(board[r].size()):
			var tile = board[r][c]
			var screen_row = r - 2
			if screen_row < 0:
				continue
			var background_tex = tile_textures[0]
			var pos = Vector2(offset.x + c * tile_size, offset.y + screen_row * tile_size)
			if background_tex:
				draw_texture_rect(background_tex, Rect2(pos, Vector2(tile_size, tile_size)), false)
			if tile != Enums.TileType.BLANK:
				var row_from_bottom = board.size() - 1 - r
				var use_game_over_tex = game_over_progress > 0.0 and row_from_bottom < revealed_rows
				var tex = game_over_tex if use_game_over_tex else get_tile_texture(tile, game_state.players.size())
				var alpha = get_row_fade_alpha(r)
				if tex:
					draw_texture_rect(tex, Rect2(pos, Vector2(tile_size, tile_size)), false, Color(1.0, 1.0, 1.0, alpha))

	for p in game_state.players:
		if p.active_piece != null:
			for loc in p.active_piece.locations:
				var screen_row = loc.y - 2
				if screen_row < 0:
					continue
				var row_from_bottom = board.size() - 1 - loc.y
				var use_game_over_tex = game_over_progress > 0.0 and row_from_bottom < revealed_rows
				var color_value = p.player_number if game_state.players.size() > 1 else p.active_piece.tile_type
				# A chosen player colour overrides the default per-player tile
				# (the piece carries it in; -1 means "unchanged").
				if p.active_piece.color_index >= 0:
					color_value = p.active_piece.color_index
				var tex = game_over_tex if use_game_over_tex else get_tile_texture(color_value, game_state.players.size())
				var pos = Vector2(offset.x + loc.x * tile_size, offset.y + screen_row * tile_size)
				if tex:
					draw_texture_rect(tex, Rect2(pos, Vector2(tile_size, tile_size)), false)

func reset_board_to_blank() -> void:
	for r in range(board.size()):
		for c in range(board[r].size()):
			board[r][c] = Enums.TileType.BLANK

func set_cell(row: int, col: int, value: int) -> void:
	if row < board.size() and col < board[row].size():
		board[row][col] = value

func set_active_pieces(players_state: Array) -> void:
	# Store player active piece state for _draw
	# Replace game_state.players with this lightweight version
	if game_state == null:
		game_state = {}
	game_state["players"] = []
	for pd in players_state:
		var player_entry = { "player_number": pd.player_number, "active_piece": null }
		if pd.piece_locs.size() > 0 and pd.piece_type != -1:
			var piece = PieceScript.new(pd.piece_type, pd.piece_player, 0, players_state.size())
			for j in range(pd.piece_locs.size()):
				piece.locations[j] = Vector2i(pd.piece_locs[j][0], pd.piece_locs[j][1])
			player_entry["active_piece"] = piece
		game_state["players"].append(player_entry)

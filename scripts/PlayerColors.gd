class_name PlayerColors
extends RefCounted
## Single source of truth for player colours.
##
## A player colour is NOT a new concept: it is the tile-texture index the game
## already paints a player with. GameBoard.get_tile_texture() and
## NextPiecePreview have always derived it as `player_number + 2` (tile_1.png is
## index 0, tile_2.png is index 1, …), and that mapping doubles as the player's
## number in board cells. This class keeps that derivation as the DEFAULT colour
## and adds the pieces needed to let a player pick another one: a count, a
## tap-cycle step, and the "available colours" rule that keeps players
## distinguishable. Everything colour-related goes through here so the lobby
## chips, the board, the previews and the wire format cannot disagree.

## Number of selectable colours == the tile set the players are drawn from
## (tile_1.png … tile_9.png). tile_0.png is the game-over overlay, not a player
## colour, so it is deliberately excluded.
const COUNT: int = 9
## The texture lookup in GameBoard/NextPiecePreview offsets by this.
const TEXTURE_OFFSET: int = 2
## Slots in a room (matches the 8-player cap in RoomManager / the lobby chips).
const SLOTS: int = 8

## Colour of the given player slot when nobody has picked one yet — exactly the
## value the renderer used before player colours existed.
static func default_for(player_number: int) -> int:
	return posmod(player_number, COUNT)

## Texture table index for a colour, mirroring get_tile_texture()'s lookup.
static func texture_index(color: int) -> int:
	return color + TEXTURE_OFFSET

## Index into the 10 textures loaded by GameBoard.load_textures()/
## NextPiecePreview.load_textures() (1..10 for tile_1.png … tile_9.png).
static func tile_asset_index(color: int) -> int:
	return color + TEXTURE_OFFSET + 1

## The tile art for a colour, for UI that shows a colour as an image (the lobby
## player chips).
static func texture_path(color: int) -> String:
	return "res://assets/tile_%d.png" % (default_for(color) + 1)

## The colour the player gets when they tap their chip: the next colour that no
## other player is using. Colours wrap, and a player never lands on their own
## colour, so a tap always changes something while everyone stays distinct.
## `taken` holds the colours of the OTHER players (own colour may be in it too).
static func next_available(current: int, taken: Array) -> int:
	var color: int = posmod(current + 1, COUNT)
	for _i in range(COUNT):
		if not taken.has(color):
			return color
		color = posmod(color + 1, COUNT)
	# Every colour is claimed (more players than colours): fall back to the
	# plain next colour so a tap still does something.
	return posmod(current + 1, COUNT)

## The colours the other players in a room are holding, for a given slot.
static func colors_of_others(player_colors: Array, player_number: int) -> Array:
	var others: Array = []
	for i in range(mini(player_colors.size(), SLOTS)):
		if i == player_number:
			continue
		others.append(int(player_colors[i]))
	return others

## A normalised palette of exactly SLOTS entries: known colours kept, unknown
## or missing ones fall back to that slot's default. Never returns null so the
## callers can index it blindly.
##
## Pure logic with no engine dependencies, so headless `-s` tests can use it via
## preload("res://scripts/PlayerColors.gd") without the global class cache.
static func normalize(palette: Variant) -> Array:
	var out: Array = []
	for i in range(SLOTS):
		var color: int = -1
		if palette is Array and i < (palette as Array).size():
			color = int((palette as Array)[i])
		out.append(color if is_valid(color) else default_for(i))
	return out

static func is_valid(color: int) -> bool:
	return color >= 0 and color < COUNT

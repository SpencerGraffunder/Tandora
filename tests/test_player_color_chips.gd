extends Node
## Issue #16 lobby-side contract test: the room's player chips are the colour
## picker. Each chip must show the colour its slot is drawn with, tapping one of
## YOUR chips must ask the server for your next free colour, tapping someone
## else's chip must ask for nothing, and a chip only changes when the server
## says it did (the echo) — so every client in the room stays in agreement.
##
## Run headless (no server needed):
##   godot --headless res://tests/test_player_color_chips.tscn
## Exits 0 on success, 1 on any failure.

const PlayerColorsScript = preload("res://scripts/PlayerColors.gd")

const CHIP_PATHS: Array[String] = [
	"RoomPanel/VBoxContainer/PlayerList/P1",
	"RoomPanel/VBoxContainer/PlayerList/P2",
	"RoomPanel/VBoxContainer/PlayerList/P3",
	"RoomPanel/VBoxContainer/PlayerList/P4",
	"RoomPanel/VBoxContainer/PlayerList/P5",
	"RoomPanel/VBoxContainer/PlayerList/P6",
	"RoomPanel/VBoxContainer/PlayerList/P7",
	"RoomPanel/VBoxContainer/PlayerList/P8",
]

var failures := 0
# Records rpc_set_player_color(player_number, color) calls instead of sending.
var _requested: Array = []

func _check(ok: bool, label: String) -> void:
	if not ok:
		failures += 1
		printerr("CHECK FAILED: " + label)

func _chip(lobby: Node, index: int) -> TextureButton:
	return lobby.get_node(CHIP_PATHS[index])

## Emulate the server's message: one palette, tagged with the slot that was
## tapped. This is exactly what rpc_player_colors delivers on a real connection.
func _echo(net, slot: int, color: int) -> void:
	var palette: Array = []
	for i in range(PlayerColorsScript.SLOTS):
		palette.append(color if i == slot else net.get_player_color(i))
	net.rpc_player_colors(palette, slot)

## After `player_colors` is thrown away the chips must still be able to repaint
## from the defaults, which is what a fresh lobby does.
func _repaints_after_reset(lobby, net) -> bool:
	var palette: Array = []
	for i in range(PlayerColorsScript.SLOTS):
		palette.append(net.get_player_color(i))
	net.rpc_player_colors(palette, 1)
	return _chip_texture(lobby, 1) == PlayerColorsScript.texture_path(1)

func _chip_texture(lobby: Node, index: int) -> String:
	var tex := _chip(lobby, index).texture_normal
	if tex is Texture2D and (tex as Texture2D).resource_path != "":
		return (tex as Texture2D).resource_path
	return "<none>"

func _ready() -> void:
	var net := get_node("/root/Network")
	# Lobby._ready() bails out on a dedicated server, and a headless run IS one.
	net.is_dedicated_server = false
	net.starting_player_number = 0
	net.apply_player_colors([])
	# Stand in for the wire so the test can see what the lobby asks the server.
	net.player_color_request_hook = Callable(self, "_stub_set_player_color")

	var lobby: Control = load("res://scenes/Lobby.tscn").instantiate()
	add_child(lobby)
	lobby.set_deferred("size", Vector2(540.0, 960.0))
	for _i in range(4):
		await get_tree().process_frame
	net.is_dedicated_server = true

	lobby._show_room_panel()

	# --- a 3-player room: I own P1 and P2 --------------------------------
	# Setting the spinbox normally reports to the server; there is no server in
	# this scene test, so drive the field the way Lobby's own guard does.
	lobby._updating_local_players = true
	lobby.local_players_spinbox.value = 2
	lobby._updating_local_players = false
	lobby._room_player_count = 3
	lobby._refresh_player_chips()
	for i in range(3):
		_check(_chip(lobby, i).visible, "chip %d is visible in a 3-player room" % (i + 1))
	_check(not _chip(lobby, 3).visible, "chip 4 stays hidden in a 3-player room")

	# --- chips show the default colours (unchanged look for existing rooms)
	for i in range(3):
		_check(_chip_texture(lobby, i) == PlayerColorsScript.texture_path(i),
			"chip %d shows its default colour" % (i + 1))

	# --- chips follow the palette, including colours nobody defaults to ----
	net.apply_player_colors([5, 1, 2])
	lobby._refresh_player_chips()
	_check(_chip_texture(lobby, 0) == PlayerColorsScript.texture_path(5),
		"chip 1 follows a chosen colour")
	_check(_chip_texture(lobby, 1) == PlayerColorsScript.texture_path(1),
		"chip 2 keeps its default colour")

	# --- tapping MY chip asks for the next colour nobody else wears -------
	_requested.clear()
	_chip(lobby, 0).pressed.emit()
	_check(_requested.size() == 1, "tapping my chip sends one colour request")
	if _requested.size() == 1:
		_check(int(_requested[0][0]) == 0, "the request is for my slot (P1)")
		var others: Array = PlayerColorsScript.colors_of_others(net.player_colors, 0)
		_check(int(_requested[0][1]) == PlayerColorsScript.next_available(5, others),
			"the request is for the next free colour (not my own, not a taken one)")
	_check(int(_requested[0][1]) != 5, "a tap never asks for the colour I already have")

	# A second tap keeps walking the palette and never repeats a taken colour.
	_requested.clear()
	_chip(lobby, 1).pressed.emit()
	_check(_requested.size() == 1, "my second player's chip is tappable too")
	if _requested.size() == 1:
		_check(int(_requested[0][0]) == 1, "the second request is for P2")
		var others2: Array = PlayerColorsScript.colors_of_others(net.player_colors, 1)
		_check(not others2.has(int(_requested[0][1])),
			"P2's new colour is not worn by anyone else")

	# --- tapping SOMEONE ELSE'S chip asks for nothing ---------------------
	_requested.clear()
	_chip(lobby, 2).pressed.emit()
	_check(_requested.is_empty(), "tapping another player's chip sends nothing")

	# --- single player: chips are previews, not controls ------------------
	lobby._room_player_count = 1
	lobby._refresh_player_chips()
	_requested.clear()
	_chip(lobby, 0).pressed.emit()
	_check(_requested.is_empty(), "in single player a tap sends nothing (colour follows the piece)")

	# --- the chip only changes on the server's echo -----------------------
	lobby._room_player_count = 3
	lobby._refresh_player_chips()
	var before := _chip_texture(lobby, 0)
	_chip(lobby, 0).pressed.emit()
	_check(_chip_texture(lobby, 0) == before,
		"a tap alone does not repaint the chip (the server decides)")
	_echo(net, 0, 8)  # what the room's peers receive
	_check(_chip_texture(lobby, 0) == PlayerColorsScript.texture_path(8),
		"the server echo repaints my chip")
	_check(int(net.get_player_color(0)) == 8, "the palette records the echoed colour")
	_echo(net, 2, 3)
	_check(_chip_texture(lobby, 2) == PlayerColorsScript.texture_path(3),
		"another player's echoed colour repaints their chip too")

	# --- every colour can be shown ---------------------------------------
	for color in range(PlayerColorsScript.COUNT):
		_echo(net, 0, color)
		_check(_chip_texture(lobby, 0) == PlayerColorsScript.texture_path(color),
			"chip 1 can display colour %d" % color)

	# --- the renderers use the same palette ------------------------------
	_check(int(net.get_player_color(1)) == 1, "an untouched slot still reads its default")
	net.player_colors = []
	_check(int(net.get_player_color(4)) == 4, "an empty palette still answers with defaults")

	_check(_repaints_after_reset(lobby, net), "the chips still repaint after a palette reset")

	# --- the server's own seat bookkeeping (RoomManager) -----------------
	# Colours hang off seat numbers, and seat numbers move when the roster
	# changes, so RoomManager has to carry the palette through the shift.
	var room_code: String = RoomManager.create_room(901, 0, 2, "chips-host")
	RoomManager.join_room(902, room_code, 1, "chips-guest")
	var room = RoomManager.rooms[room_code]
	room.player_colors[0] = 5
	room.player_colors[2] = 6
	_check(room.player_colors[0] == 5 and room.player_colors[2] == 6,
		"the room records each seat's chosen colour")
	RoomManager.update_local_players(901, 3)
	_check(room.player_colors[0] == 5,
		"the host keeps its colour when its own seat count grows")
	_check(room.player_colors[2] == 2,
		"a seat that only just appeared takes its default colour")
	_check(room.player_colors[3] == 6,
		"the guest's colour travels with it when the host takes more seats")
	RoomManager.leave_room(902)
	_check(room.player_colors[0] == 5,
		"the host keeps its colour when the guest leaves")
	_check(room.player_colors[3] == 3,
		"the guest's colour goes back into the pool")
	_check(room.total_players() == 3, "the room is left with just the host's three seats")
	RoomManager.dissolve_room(room_code)

	if failures:
		printerr("test_player_color_chips: %d CHECK(S) FAILED" % failures)
	else:
		print("test_player_color_chips: ALL CHECKS PASSED")
	get_tree().quit(1 if failures else 0)

func _stub_set_player_color(player_number: int, color: int) -> void:
	_requested.append([player_number, color])

extends Node
## Screenshot harness for the lobby's tap-your-colour picker (issue #16). Not an
## assertion test: it renders the room panel's player chips before and after a
## tap, so the mechanic can be reviewed as before/after frames.
##
## The lobby repaints only from the server's echo, and no server is running
## here, so the harness feeds the client exactly the two echoes a real tap
## produces (the requested slot, plus the swap that keeps colours unique) via
## Network.rpc_player_colors — the same entry point the network layer uses.
##
## Runs on a real (GL) display, e.g. under Xvfb:
##
##   TANDORA_SERVER_URL=ws://127.0.0.1:59999 \
##     xvfb-run -a godot --path . res://tests/capture_player_colors.tscn \
##       -- --out_dir=/abs/path --pos=60,60
##
## The override matters: the lobby auto-connects on boot, and without it these
## frames would be rendered against the live public server. The dead port keeps
## the run on the loopback interface (the two "RPC via a peer which is not
## connected" lines in the log are that leaderboard request failing locally —
## expected, and the chips do not depend on it).
##
## Prints `SHOT <path>` per written file and `CAPTURE_DONE` at the end.

const PlayerColorsScript = preload("res://scripts/PlayerColors.gd")
const VIEWPORT_SIZE := Vector2i(540, 960)
const SEATS := 8

func _ready() -> void:
	var out_dir := _arg("--out_dir", ".")
	var pos := _arg("--pos", "60,60").split(",")
	var window := get_window()
	window.size = VIEWPORT_SIZE
	if pos.size() == 2:
		window.position = Vector2i(int(pos[0]), int(pos[1]))

	var network := get_node("/root/Network")
	# The lobby bails out of _ready() when it thinks it is the dedicated server;
	# make sure it behaves like a client here.
	network.is_dedicated_server = false

	var lobby: Control = load("res://scenes/Lobby.tscn").instantiate()
	add_child(lobby)
	await _settle(10)
	lobby.size = window.size
	# A room with eight seats. room_joined is what opens the room panel and
	# paints the chip list, so this drives the same path the game uses.
	network.room_joined.emit(SEATS, "abc")
	await _settle(8)

	await _snap(out_dir + "/colors-before.png")

	# Player 1's chip, tapped: the client asks for the next colour nobody else
	# wears and the server answers with the echo(s) that repaint the chips.
	# Applied twice, so the frames show the cycle rather than a single hop.
	network.apply_player_colors([])  # local defaults, as Lobby._ready does
	var slot := 0
	for tap in range(2):
		var previous: int = network.get_player_color(slot)
		var others: Array = PlayerColorsScript.colors_of_others(network.player_colors, slot)
		var next_color: int = PlayerColorsScript.next_available(previous, others)
		# The room's answer, exactly as the network layer delivers it: the whole
		# palette, tagged with the slot that was tapped.
		var palette: Array = []
		for i in range(PlayerColorsScript.SLOTS):
			var color: int = network.get_player_color(i)
			if color == next_color:
				color = previous  # the swap: nobody wears two colours
			palette.append(next_color if i == slot else color)
		network.rpc_player_colors(palette, slot)
		await _settle(8)
		await _snap(out_dir + ("/colors-tap1.png" if tap == 0 else "/colors-tap2.png"))
		print("SHOT slot %d tap %d: colour %d -> %d" % [slot, tap + 1, previous, next_color])

	print("CAPTURE_DONE")
	get_tree().quit(0)

func _snap(path: String) -> void:
	var image := get_tree().root.get_texture().get_image()
	var err := image.save_png(path)
	if err != OK:
		printerr("CAPTURE FAILED: %s (error %d)" % [path, err])
		get_tree().quit(1)
	print("SHOT " + path)

func _settle(frames: int) -> void:
	for _i in range(frames):
		await get_tree().process_frame

func _arg(prefix: String, fallback: String) -> String:
	# Harness arguments ride after `--`, which is exactly what
	# get_cmdline_user_args() returns.
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with(prefix + "="):
			return arg.get_slice("=", 1)
	return fallback

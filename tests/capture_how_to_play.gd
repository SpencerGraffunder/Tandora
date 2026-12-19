extends Node
## Screenshot harness for the lobby's How to Play popup (issue #14). Not an
## assertion test: it renders the lobby, then the popup with its content, and
## writes both PNGs so a UI change can be reviewed as before/after frames.
##
## Runs on a real (GL) display, e.g. under Xvfb:
##   xvfb-run -a godot --path . res://tests/capture_how_to_play.tscn \
##     -- --out_dir=/abs/path --pos=60,60
## Prints `SHOT <path>` per written file and `CAPTURE_DONE` at the end.

const VIEWPORT_SIZE := Vector2i(540, 960)
const POPOUT_PATH := "HowToPlayPanel"
const OPEN_BUTTON_PATH := "HowToPlayButton"

func _ready() -> void:
	var out_dir := _arg("--out_dir", ".")
	var pos := _arg("--pos", "60,60").split(",")
	var window := get_window()
	window.size = VIEWPORT_SIZE
	if pos.size() == 2:
		window.position = Vector2i(int(pos[0]), int(pos[1]))

	var lobby: Control = load("res://scenes/Lobby.tscn").instantiate()
	add_child(lobby)
	# The lobby bails out of _ready() when it thinks it is the dedicated server;
	# make sure it behaves like a client here.
	get_node("/root/Network").is_dedicated_server = false
	await _settle(10)

	var window_size := window.size
	# The lobby is anchored to the viewport, so match the real window box.
	lobby.size = window_size
	await _settle(6)

	await _snap(out_dir + "/lobby.png")
	lobby.get_node(OPEN_BUTTON_PATH).pressed.emit()
	await _settle(8)
	await _snap(out_dir + "/how-to-play.png")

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

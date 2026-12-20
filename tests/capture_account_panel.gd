extends Node
## Evidence capture for the account-linked username change (2026-12-19):
## - sign-up form shows the new Username field (password masks with '*'),
## - the log-in form hides it (username belongs to the account),
## - Settings no longer contains a username editor.
## Renders the REAL scenes/Lobby.tscn + AccountPanel and drives the same
## widget paths the game uses.
##
## The window must ALREADY be the target size — Godot/Xvfb do not honour
## mid-run resizes (a 2026-12-19 attempt produced 405x720 "16:9" shots), so
## run one pass per aspect with the resolution set at startup and an Xvfb
## screen that fits, e.g.:
##   xvfb-run -a -s "-screen 0 960x540x24" godot --path . \
##       res://tests/capture_account_panel.tscn --resolution 960x540 \
##       -- "--out_dir=docs/account-panel --tag=16x9"
## The shot is the FULL window framebuffer, so the engine's own letterbox
## bars (stretch keep-aspect) are part of the image — no post-compositing.
## The lobby must be laid out at the DESIGN viewport size, not the window
## size: sizing it to a landscape window pushed right-anchored widgets out
## of the visible content column (caught by screenshot review 2026-12-19).
## Prints `SHOT <path> <w>x<h>` per written file and `CAPTURE_DONE` at the end.

var _out_dir := "user://captures"
var _tag := "9x16"


func _ready() -> void:
	# xvfb-run can hand the whole `-- "a b"` tail back as ONE argument, so
	# re-split everything on whitespace before parsing.
	var tokens: PackedStringArray = []
	for arg in OS.get_cmdline_user_args():
		tokens.append_array(arg.split(" ", false))
	for tok in tokens:
		if tok.begins_with("--out_dir="):
			_out_dir = tok.trim_prefix("--out_dir=")
		elif tok.begins_with("--tag="):
			_tag = tok.trim_prefix("--tag=")
	DirAccess.make_dir_recursive_absolute(_out_dir)
	get_node("/root/Network").is_dedicated_server = false
	await _settle(4)

	var lobby: Control = load("res://scenes/Lobby.tscn").instantiate()
	add_child(lobby)
	await _settle(8)
	# Design viewport size (e.g. 540x960), NOT the window size — the canvas
	# keeps its aspect, and a lobby stretched to the window width would hang
	# right-anchored widgets outside the visible column.
	lobby.size = get_viewport().get_visible_rect().size
	await _settle(4)

	var panel: Control = lobby.get_node("AccountPanel")
	panel.open("Sign in to create a room.")
	panel.signup_mode_button.pressed.emit()
	panel.email_lineedit.text = "player@example.com"
	panel.username_lineedit.text = "PixelPilot"
	panel.password_lineedit.text = "cats"
	await _settle(8)
	await _snap(_out_dir.path_join("account-signup-%s.png" % _tag))

	panel.login_mode_button.pressed.emit()
	await _settle(6)
	await _snap(_out_dir.path_join("account-login-%s.png" % _tag))

	panel.close()
	await _settle(4)
	lobby.get_node("SettingsButton").pressed.emit()
	await _settle(6)
	await _snap(_out_dir.path_join("settings-%s.png" % _tag))

	print("CAPTURE_DONE")
	get_tree().quit(0)


func _settle(frames: int) -> void:
	for _i in frames:
		await get_tree().process_frame


func _snap(path: String) -> void:
	# Whole window framebuffer (black bars included), not the cropped content
	# column the root viewport texture reports under stretch keep-aspect.
	var img := get_window().get_texture().get_image()
	var err := img.save_png(path)
	if err != OK:
		push_error("capture save failed: ", path, " err ", err)
		get_tree().quit(1)
		return
	print("SHOT ", path, " ", img.get_width(), "x", img.get_height())

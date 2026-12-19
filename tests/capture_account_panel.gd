extends Node
## Evidence capture for the AccountPanel fixes (2026-12-19):
## - the masked password renders as '*' (the pixel font lacks the engine
##   default bullet, which drew tofu boxes),
## - the sign-up form has no confirm-password row.
## Renders the REAL scenes/AccountPanel.tscn and drives the same widget
## paths the Lobby overlay uses (open() + the mode buttons).
##
## Run:
##   xvfb-run -a godot --path . res://tests/capture_account_panel.tscn \
##       -- "--out_dir=docs/account-panel"
##
## Safe offline: AccountPanel alone never connects to any server (only
## Lobby.tscn calls Network.connect_to_server).

const OUT_ARG := "--out_dir="

var _out_dir := "user://captures"


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with(OUT_ARG):
			_out_dir = arg.trim_prefix(OUT_ARG)
	DirAccess.make_dir_recursive_absolute(_out_dir)
	var panel: Control = load("res://scenes/AccountPanel.tscn").instantiate()
	add_child(panel)
	panel.visible = true
	panel.open("Sign in to create a room.")
	panel.signup_mode_button.pressed.emit()
	panel.email_lineedit.text = "player@example.com"
	panel.password_lineedit.text = "cats"
	for _i in 4:
		await get_tree().process_frame
	var img := get_viewport().get_texture().get_image()
	var path := _out_dir.path_join("account-signup.png")
	var err := img.save_png(path)
	if err != OK:
		push_error("capture save failed: ", path, " err ", err)
		get_tree().quit(1)
		return
	print("CAPTURE_SAVED ", path)
	get_tree().quit(0)

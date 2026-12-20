extends Node
## Evidence capture for the account-linked username change (2026-12-19):
## - sign-up form shows the new Username field (password masks with '*'),
## - the log-in form hides it (username belongs to the account),
## - Settings no longer contains a username editor.
## Renders the REAL scenes/Lobby.tscn + AccountPanel and drives the same
## widget paths the game uses, at all target aspect ratios.
##
## Run:
##   xvfb-run -a godot --path . res://tests/capture_account_panel.tscn \
##       -- "--out_dir=docs/account-panel"
##
## Safe offline: nothing is sent to the server; the lobby's boot connect
## just fails locally (like capture_how_to_play does).

const SIZES := {
	"9x16": Vector2i(720, 1280),
	"16x9": Vector2i(1280, 720),
	"1x1": Vector2i(900, 900),
}

var _out_dir := "user://captures"


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out_dir="):
			_out_dir = arg.trim_prefix("--out_dir=")
	DirAccess.make_dir_recursive_absolute(_out_dir)
	get_node("/root/Network").is_dedicated_server = false
	var window := get_window()
	for tag in SIZES:
		window.size = SIZES[tag]
		await _settle(6)
		# Fresh lobby per size so the anchors recompute against the new box.
		var lobby: Control = load("res://scenes/Lobby.tscn").instantiate()
		add_child(lobby)
		await _settle(8)
		lobby.size = window.size
		await _settle(4)

		var panel: Control = lobby.get_node("AccountPanel")
		panel.open("Sign in to create a room.")
		panel.signup_mode_button.pressed.emit()
		panel.email_lineedit.text = "player@example.com"
		panel.username_lineedit.text = "PixelPilot"
		panel.password_lineedit.text = "cats"
		await _settle(8)
		await _snap(_out_dir.path_join("account-signup-%s.png" % tag))

		panel.login_mode_button.pressed.emit()
		await _settle(6)
		await _snap(_out_dir.path_join("account-login-%s.png" % tag))

		panel.close()
		await _settle(4)
		lobby.get_node("SettingsButton").pressed.emit()
		await _settle(6)
		await _snap(_out_dir.path_join("settings-%s.png" % tag))

		lobby.queue_free()
		await _settle(4)

	print("CAPTURE_DONE")
	get_tree().quit(0)


func _settle(frames: int) -> void:
	for _i in frames:
		await get_tree().process_frame


func _snap(path: String) -> void:
	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(path)
	if err != OK:
		push_error("capture save failed: ", path, " err ", err)
		get_tree().quit(1)
		return
	print("SHOT ", path)

extends Node
## Issue #13 contract test: turning the touchscreen controls OFF must KEEP a
## pause affordance — the same icon, full width, a very low strip at the
## bottom of the screen — while the full control pad returns untouched when
## they are ON. Flips the flag twice to prove both transitions.
##
## Run headless (no server needed):
##   godot --headless res://tests/test_compact_pause.tscn
## Exits 0 on success, 1 on any failure.

var failures := 0

func _check(ok: bool, label: String) -> void:
	if not ok:
		failures += 1
		printerr("CHECK FAILED: " + label)

func _ready() -> void:
	var net := get_node("/root/Network")
	for mode in [true, false, true]:
		net.touchscreen_enabled = mode
		var main: Control = load("res://scenes/Main.tscn").instantiate()
		add_child(main)
		main._update_touch_buttons()  # the exact production entry point
		var area := main.get_node("Player1Area")
		var top := main.get_node("Player1Area/VBoxContainer/TopButtonRow")
		var bottom := main.get_node("Player1Area/VBoxContainer/BottomButtonRow")
		var pause: TextureButton = top.get_node("PauseButton")
		_check(area.visible, "pause area stays visible (touch=%s)" % mode)
		_check(pause.visible, "pause button visible (touch=%s)" % mode)
		_check(top.get_node("RotateLeftButton").visible == mode,
			"rotate-left follows the toggle (touch=%s)" % mode)
		_check(top.get_node("RotateRightButton").visible == mode,
			"rotate-right follows the toggle (touch=%s)" % mode)
		_check(bottom.visible == mode,
			"bottom control row follows the toggle (touch=%s)" % mode)
		_check(absf(area.anchor_right - 1.0) < 0.001 and area.anchor_left < 0.001,
			"area spans full width (touch=%s)" % mode)
		if mode:
			_check(absf(area.anchor_top - 0.6) < 0.001
				and absf(area.anchor_bottom - 0.9) < 0.001,
				"full pad keeps its 0.6..0.9 band")
			_check(pause.stretch_mode == TextureButton.STRETCH_KEEP_CENTERED,
				"full mode keeps the original icon stretch")
			_check(not pause.ignore_texture_size,
				"full mode keeps the original sizing")
		else:
			_check(area.anchor_bottom - area.anchor_top <= 0.12,
				"compact strip is very low (<=12% of screen height)")
			_check(area.anchor_bottom > area.anchor_top,
				"compact strip still occupies screen (never zero height)")
			_check(pause.stretch_mode == TextureButton.STRETCH_KEEP_ASPECT_CENTERED,
				"compact pause letterboxes the same icon (no squish)")
			_check(pause.ignore_texture_size,
				"compact pause may shrink into the strip")
		main.free()
	await get_tree().process_frame
	if failures:
		printerr("test_compact_pause: %d CHECK(S) FAILED" % failures)
	else:
		print("test_compact_pause: ALL CHECKS PASSED")
	get_tree().quit(1 if failures else 0)

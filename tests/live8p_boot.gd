extends Node
## Wrapper scene for the live 8-player capture: boots the real Lobby as the
## current scene and parks the driver as a DIRECT child of the window root,
## so the Lobby -> Main scene change does not free it.

func _ready() -> void:
	var driver: Node = load("res://tests/live8p_driver.gd").new()
	driver.name = "Live8PDriver"
	get_tree().root.add_child.call_deferred(driver)
	# Deferred: change_scene during _ready hits a locked scene tree.
	get_tree().call_deferred("change_scene_to_file", "res://scenes/Lobby.tscn")

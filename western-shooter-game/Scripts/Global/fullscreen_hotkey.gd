extends Node
## F11 or Alt+Enter switches between fullscreen and a window, anywhere in the game
## (main menu, in a match, in the Esc menu). The choice is saved like the Options toggle.
##
## Added once to the root of the scene tree by GameSettings.install_hotkey(), so it survives
## scene changes (menu -> level -> menu). Purely local - nothing is sent over the network.

const GameSettings = preload("res://Scripts/Global/game_settings.gd")


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS   # works even if the game is ever paused


## _input (not _unhandled_input) so a focused text box or button can't swallow the key.
func _input(event: InputEvent) -> void:
	if !(event is InputEventKey) or !event.pressed or event.echo: return
	var key: int = event.physical_keycode
	if key == KEY_F11 or (event.alt_pressed and (key == KEY_ENTER or key == KEY_KP_ENTER)):
		GameSettings.set_fullscreen(!GameSettings.is_fullscreen())
		get_viewport().set_input_as_handled()

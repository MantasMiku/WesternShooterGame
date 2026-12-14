extends Node
# Throwaway: screenshots of parts of the new map. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
func _wait(t: float) -> void: await get_tree().create_timer(t).timeout
func _ready():
	get_window().size = Vector2i(1280, 720)
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 1, "team": 0, "bots": 0, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(6.0)
	level.game_mode.state_left = 9999.0
	level.get_node("1").frozen = true
	for c in level.get_children():
		if c is CanvasLayer: c.visible = false
	level.get_node("WorldEnvironment").environment.ambient_light_energy = 6.0
	var cam := Camera3D.new(); level.add_child(cam); cam.make_current(); cam.fov = 85
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://_probe_delete_me/look"))
	var views := [
		["A_corr_end_west", Vector3(-44, 30.2, 17.5), Vector3(-56, 30.0, 17.5)],
		["B_corr_end_up", Vector3(-48, 30.2, 17.5), Vector3(-44, 36.0, 15.0)],
		["C_corr_mid", Vector3(-28, 30.2, 11.0), Vector3(-46, 31.0, 16.0)],
		["D_over_r34", Vector3(-20, 52.0, 40.0), Vector3(-42, 30.0, 14.0)],
		["E_r6_from_above", Vector3(-35, 45.0, 0.0), Vector3(-40, 34.0, 15.0)],
		["F_door4", Vector3(6, 23.2, 28), Vector3(-6, 23.0, 28)],
		["G_door4_other", Vector3(-12, 23.2, 28), Vector3(-2, 23.0, 28)],
		["H_r7_top", Vector3(-62, 58.0, 22), Vector3(-90, 56.0, 18)],
	]
	for v in views:
		cam.look_at_from_position(v[1], v[2])
		await _wait(0.5)
		get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/look/%s.png" % v[0])
	get_tree().quit()

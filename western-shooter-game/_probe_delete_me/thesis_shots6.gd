extends Node
# Throwaway: new thesis screenshots (wave with upgrades HUD, boss, upgrade terminal). Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var me
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _process(_d):
	if me and is_instance_valid(me): me.health = me.max_health
func _shot(file: String) -> void:
	for i in 3: await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/thesis/" + file)
func _look(from: Vector3, at: Vector3) -> void:
	me.global_position = from
	me.velocity = Vector3.ZERO
	var d := at - (from + Vector3.UP * 1.6)
	me.rotation.y = atan2(-d.x, -d.z)
	await _wait(0.15)
	var cam := get_viewport().get_camera_3d()
	cam.look_at(at)
func _ready():
	DirAccess.make_dir_recursive_absolute("res://_probe_delete_me/thesis")
	get_window().size = Vector2i(1920, 1080)
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 2, "team": 0, "bots": 0, "host_port": 9971, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.3)
	get_tree().current_scene = level
	await _wait(8.0)
	var gm = level.game_mode
	gm.state_left = 0.05
	await _wait(0.5)
	gm._to_spawn = 100
	me = gm._me()
	me.input_enabled = false
	var s: Dictionary = gm.stats[me.combat_id]
	s.money = 3450
	s.damage = 2
	s.rate = 1
	s.mag = 1
	s["ab_charge"] = 1
	s["x_crit"] = 1
	gm._send_stats()
	gm._send_levels(me.combat_id)
	# 1) wave in the hall
	await _look(Vector3(-40, 0.1, -36), Vector3(-52, 1.3, -33))
	var zid := 6000
	for i in 7:
		zid += 1
		gm._z_spawn(zid, ["walker", "runner", "walker", "brute", "walker", "runner", "walker"][i], 3, Vector3(-53 + randf_range(-3, 3), 0.5, -33 + randf_range(-5, 5)), false)
	await _wait(0.7)
	for z in gm._zombies.values(): z.set_physics_process(false)
	await _wait(0.3)
	await _shot("ws_wave2.png")
	for k in gm._zombies.keys(): gm._z_kill(k)
	await _wait(1.0)
	# 2) boss among zombies
	await _look(Vector3(-42, 0.1, -36), Vector3(-52, 2.0, -34))
	gm._z_spawn(6100, "brute", 6, Vector3(-52, 0.5, -34), true)
	gm._z_spawn(6101, "walker", 6, Vector3(-50, 0.5, -37.5), false)
	gm._z_spawn(6102, "runner", 6, Vector3(-50.5, 0.5, -31), false)
	await _wait(0.5)
	for z in gm._zombies.values(): z.set_physics_process(false)
	await _wait(0.3)
	await _shot("ws_boss2.png")
	for k in gm._zombies.keys(): gm._z_kill(k)
	# 3) terminal with the window open
	var t = gm._terminals[0]
	await _look(t.global_position + t.facing * 1.6 + Vector3.UP * 0.05, t.global_position + Vector3.UP * 0.9)
	await _wait(0.6)
	await _shot("ws_terminal.png")
	gm._open_menu()
	await _wait(0.4)
	await _shot("ws_terminal_menu.png")
	gm._close_menu()
	get_tree().quit()

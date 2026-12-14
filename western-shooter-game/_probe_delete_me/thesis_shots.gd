extends Node
# Throwaway: takes the screenshots for the thesis. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var level
var me: CharacterBody3D
var gm
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
## Puts our own player's eye at `eye`, looking at `target` (so the shot has the real HUD and gun).
func _aim(eye: Vector3, target: Vector3) -> void:
	var eye_h: float = me.camera.global_position.y - me.global_position.y
	me.global_position = eye - Vector3(0, eye_h, 0)
	me.velocity = Vector3.ZERO
	var dir := (target - eye).normalized()
	me.rotation.y = atan2(-dir.x, -dir.z)
	me.camera.rotation.x = asin(clampf(dir.y, -1, 1))
func _shot(n: String) -> void:
	me.health = me.max_health
	me.health_changed.emit(me.health)
	await _wait(0.7)
	get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/thesis/%s.png" % n)
func _zombie(kind: String, pos: Vector3, boss := false) -> Node:
	gm._next_zid += 1
	gm._to_all("_z_spawn", [gm._next_zid, kind, 3, pos, boss])
	var z = gm._zombies[gm._next_zid]
	z.set_physics_process(false)   # stand still for the photo
	return z
func _ready():
	get_window().size = Vector2i(1600, 900)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://_probe_delete_me/thesis"))
	level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 1, "team": 0, "bots": 0, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Mantas"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(6.0)
	gm = level.game_mode
	gm.state_left = 9999.0
	me = level.get_node("1")
	me.frozen = true
	var id: int = me.combat_id
	# 4. Door 2 with its price sign and the "put money in" prompt.
	gm.stats[id].money = 650
	gm._send_stats()
	_aim(Vector3(-64.4, 11.6, -34.6), Vector3(-67, 12.9, -34))
	await _wait(0.3)
	await _shot("ws_door_prompt")
	# 6. A boss next to normal enemies + power-up drops, with power-ups in the HUD.
	gm.stats[id].mag = 2; gm.stats[id].rate = 1; gm.stats[id].regen = 1
	gm._send_stats()
	_zombie("walker", Vector3(-51.0, 0.3, -28.6))
	_zombie("brute", Vector3(-52.5, 0.3, -31.0), true)
	_zombie("runner", Vector3(-51.0, 0.3, -33.4))
	gm._next_drop += 1
	gm._to_all("_drop_spawn", [gm._next_drop, "reload", Vector3(-48.3, 0.9, -29.6)])
	gm._next_drop += 1
	gm._to_all("_drop_spawn", [gm._next_drop, "regen", Vector3(-48.3, 0.9, -32.4)])
	_aim(Vector3(-44.2, 1.7, -31.0), Vector3(-52, 1.3, -31))
	await _wait(1.5)
	await _shot("ws_boss_powerups")
	for zid in gm._zombies.keys(): gm._to_all("_z_kill", [zid])
	for did in gm._drops.keys(): gm._to_all("_drop_remove", [did])
	get_tree().quit()

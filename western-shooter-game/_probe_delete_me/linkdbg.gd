extends Node
# Throwaway: why are drop links rejected? Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var out := PackedStringArray()
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _ray(space, a: Vector3, b: Vector3) -> String:
	var q := PhysicsRayQueryParameters3D.create(a, b, 0b01)
	q.hit_from_inside = true
	var h: Dictionary = space.intersect_ray(q)
	if h.is_empty(): return "clear"
	return "HIT %s at %s n=%s" % [h.collider.name if h.collider else "?", (h.position as Vector3).snappedf(0.01), (h.normal as Vector3).snappedf(0.01)]
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 1, "team": 0, "bots": 0, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(8.0)
	level.game_mode.state_left = 9999.0
	var space = level.get_world_3d().direct_space_state
	for h in [0.1, 0.3, 0.6, 1.0, 1.5, 2.0, 2.5]:
		for z in [17.0, 18.0, 18.95]:
			var from := Vector3(-143.0, 73.5 + h, z)
			out.append("h %.1f z %.2f: %s" % [h, z, _ray(space, from, from + Vector3.LEFT * 3.0)])
	for x in [-143.0, -144.0, -145.0, -146.0, -147.0]:
		out.append("down at x %.1f: %s   up: %s" % [x, _ray(space, Vector3(x, 78, 18.95), Vector3(x, 70, 18.95)), _ray(space, Vector3(x, 74.6 if x < -144.5 else 74.1, 18.95), Vector3(x, 80, 18.95))])
	var reg = level.get_node("ZombieNavigation")
	var again: Array = level._add_zombie_nav_links(reg.navigation_mesh, level.get_meta("zombie_nav_map"), [])
	out.append("links when run again now: %d" % again.size())
	var f := FileAccess.open("res://_probe_delete_me/linkdbg.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
	get_tree().quit()

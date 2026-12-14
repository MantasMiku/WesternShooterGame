extends Node
# Throwaway: are these candidate pickup spots reachable (both ways) from the start? Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
const C := [
	Vector3(-41.4, 0.5, -41.8), Vector3(-59.8, 10.5, -55.3), Vector3(-26.2, 0.5, -33.9), Vector3(-48.4, 10.5, -45.2),
	Vector3(-79.1, 10.5, -11.2), Vector3(-71.2, 10.5, -33.6), Vector3(-80.0, 15.0, -21.2), Vector3(-58.7, 15.9, -34.7),
	Vector3(0.5, 21.5, 13.2), Vector3(3.8, 21.5, 28.6), Vector3(14.2, 34.0, 34.9), Vector3(-29.2, 34.0, 63.2), Vector3(-12.2, 34.0, 64.8),
	Vector3(-20, 28.5, 15), Vector3(-49, 28.5, 12), Vector3(-32.6, 5.0, -33.8),
	Vector3(-95, 62, 18), Vector3(-108.0, 64.9, 18.4), Vector3(-122.8, 68.0, 18.4),
	Vector3(-182.3, 75.5, 12.9), Vector3(-207.6, 75.5, 11.5), Vector3(-154.8, 75.5, 37.2), Vector3(-154.8, 75.5, -11.1),
]
var out := PackedStringArray()
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 2, "team": 0, "bots": 0, "host_port": 9951, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.3)
	get_tree().current_scene = level
	await _wait(8.0)
	var map: RID = level.get_meta("zombie_nav_map", RID())
	var start: Vector3 = NavigationServer3D.map_get_closest_point(map, Vector3.ZERO)
	var space = level.get_world_3d().direct_space_state
	for c in C:
		var p: Vector3 = NavigationServer3D.map_get_closest_point(map, c)
		var to: PackedVector3Array = NavigationServer3D.map_get_path(map, start, p, true)
		var back: PackedVector3Array = NavigationServer3D.map_get_path(map, p, start, true)
		var ok_to: bool = to.size() > 0 and to[to.size() - 1].distance_to(p) < 1.0
		var ok_back: bool = back.size() > 0 and back[back.size() - 1].distance_to(start) < 1.0
		var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 0.5, p + Vector3.UP * 3.5, 1)
		var head: bool = space.intersect_ray(q).is_empty()
		var q2 := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 0.5, p + Vector3.DOWN * 2.0, 1)
		var fl: Dictionary = space.intersect_ray(q2)
		out.append("%s -> mesh %s  to %s back %s headroom %s floor %s" % [c, p.snappedf(0.1), ok_to, ok_back, head, (fl.position as Vector3).snappedf(0.1) if !fl.is_empty() else "none"])
	var f := FileAccess.open("res://_probe_delete_me/spots_check.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
	get_tree().quit()

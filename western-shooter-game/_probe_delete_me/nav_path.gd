extends Node
# Throwaway: checks zombie navmesh paths in wave survival. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
const TARGETS := {
	"R2": Vector3(-51.6, 0.5, -30.8), "R5": Vector3(-75.4, 20.0, -1.0), "R19": Vector3(0.5, 21.5, 13.2),
	"R34": Vector3(-31.6, 26.5, 22.6), "R6": Vector3(-18.4, 34.0, 14.2), "R7": Vector3(-62.8, 44.7, 14.9),
	"R32": Vector3(-122.8, 68.0, 18.4), "R13": Vector3(-191.3, 75.5, 8.0),
}
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 1, "team": 0, "bots": 0, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(7.0)
	level.game_mode.state_left = 9999.0
	var out := PackedStringArray()
	var maps := {"zombie": level.get_meta("zombie_nav_map", RID())}
	var w: World3D = level.get_world_3d()
	maps["default"] = w.navigation_map
	for mn in maps:
		var map: RID = maps[mn]
		if not map.is_valid():
			out.append(mn + " map invalid"); continue
		var start: Vector3 = NavigationServer3D.map_get_closest_point(map, Vector3(0, 0, 0))
		for k in TARGETS:
			var t: Vector3 = TARGETS[k]
			var tc: Vector3 = NavigationServer3D.map_get_closest_point(map, t)
			var path: PackedVector3Array = NavigationServer3D.map_get_path(map, start, tc, true)
			var end: Vector3 = path[path.size() - 1] if path.size() > 0 else start
			var length := 0.0
			for i in range(1, path.size()): length += path[i].distance_to(path[i - 1])
			out.append("%s %s target_on_mesh=%s end=%s miss=%.2f len=%.1f pts=%d" % [mn, k, tc.snappedf(0.1), end.snappedf(0.1), end.distance_to(tc), length, path.size()])
	var f := FileAccess.open("res://_probe_delete_me/nav_path.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
	get_tree().quit()

extends Node
# Throwaway: which spawns are used as doors open + the sliding door. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var out := PackedStringArray()
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _log(s: String) -> void:
	out.append(s)
	var f := FileAccess.open("res://_probe_delete_me/frontier_check.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
func _names(gm) -> String:
	var act: Array = gm._active_spawn_points()
	var n := PackedStringArray()
	for sp in gm._spawn_points:
		if act.has(sp.pos): n.append(String(sp.name))
	return ", ".join(n)
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 2, "team": 0, "bots": 0, "host_port": 9941, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.3)
	get_tree().current_scene = level
	await _wait(8.0)
	var gm = level.game_mode
	gm.state_left = 9999.0
	_log("start (only free door open): " + _names(gm))
	var left: Array = gm.door_left.duplicate()
	for i in [1, 2, 4, 3, 5]:
		left[i] = 0
		gm._sync_doors(left)
		_log("door %d (%s) opened: %s" % [i + 1, gm.DOORS[i].title, _names(gm)])
	var map: RID = level.get_meta("zombie_nav_map", RID())
	var start: Vector3 = NavigationServer3D.map_get_closest_point(map, Vector3.ZERO)
	for sp in gm._spawn_points:
		var a2: Vector3 = NavigationServer3D.map_get_closest_point(map, sp.pos)
		var path: PackedVector3Array = NavigationServer3D.map_get_path(map, a2, start, true)
		var ok: bool = path.size() > 0 and path[path.size() - 1].distance_to(start) < 1.0
		_log("  %s at %s: snap %.2f, reaches start %s" % [sp.name, sp.pos.snappedf(0.1), a2.distance_to(sp.pos), ok])
	var cam := Camera3D.new()
	level.add_child(cam)
	cam.current = true
	cam.global_position = Vector3(2.0, 22.6, 2.0)
	cam.look_at(Vector3(-10.0, 22.4, 2.0))
	await _wait(0.8)
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/shortcut_de.png")
	get_tree().quit()

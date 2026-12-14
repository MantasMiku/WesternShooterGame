extends Node
# Throwaway: checks all chests and the doors in the rebuilt wave survival map. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var out := PackedStringArray()
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _log(s: String) -> void:
	out.append(s)
	var f := FileAccess.open("res://_probe_delete_me/chest3_check.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 2, "team": 0, "bots": 0, "host_port": 9931, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.3)
	get_tree().current_scene = level
	await _wait(8.0)
	var gm = level.game_mode
	gm.state_left = 9999.0
	var me = gm._me()
	_log("chests: %s" % str(gm._chests))
	_log("doors: %s" % str(gm._doors.map(func(d): return d.parts.map(func(p): return String(p.node.name)))))
	gm.stats[me.combat_id].money = 100000
	for i in gm._chests.size():
		me.global_position = gm._chests[i] + Vector3(0, 0.3, 1.8)
		await _wait(0.6)
		var m0: int = gm.stats[me.combat_id].money
		gm._request_chest()
		await _wait(0.3)
		_log("chest %d: near=%d prompt='%s' paid=%d" % [i, gm._chest_near(me), gm._hud_prompt.text, m0 - gm.stats[me.combat_id].money])
	# closed paid door stays shut with a player next to it
	var d = gm._doors[1].parts[0].node
	var c: Vector3 = d.global_position
	me.global_position = gm._doors[1].centre + Vector3(-2.0, -1.0, 0)
	await _wait(2.0)
	_log("door 3 (paid) moved by itself: %.2f m, its own collision layer %d" % [d.global_position.distance_to(c), d.collision_layer])
	var map: RID = level.get_meta("zombie_nav_map", RID())
	var start: Vector3 = NavigationServer3D.map_get_closest_point(map, Vector3.ZERO)
	var tgt: Vector3 = NavigationServer3D.map_get_closest_point(map, Vector3(-191, 75.5, 8))
	var path: PackedVector3Array = NavigationServer3D.map_get_path(map, start, tgt, true)
	_log("zombie path start->arena reaches: %s" % (path.size() > 0 and path[path.size() - 1].distance_to(tgt) < 1.0))
	_log("DONE")
	get_tree().quit()

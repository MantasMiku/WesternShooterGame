extends Node
# Throwaway: builds the wave survival map from the .map file (like pressing Build in the
# editor) and checks the doors and the chest still work. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var out := PackedStringArray()
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _log(s: String) -> void:
	out.append(s)
	var f := FileAccess.open("res://_probe_delete_me/rebuild_check.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	var map = level.get_node("FuncGodotMap")
	map.build()
	var names := PackedStringArray()
	for c in map.get_children(): names.append("%s(%s)" % [c.name, c.get_class()])
	_log("built children: " + ", ".join(names))
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 2, "team": 0, "bots": 0, "host_port": 9921, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.3)
	get_tree().current_scene = level
	await _wait(8.0)
	var gm = level.game_mode
	gm.state_left = 9999.0
	var me = gm._me()
	_log("doors found: %d, parts: %s" % [gm._doors.size(), str(gm._doors.map(func(d): return d.parts.map(func(p): return String(p.node.name))))])
	_log("door_left: %s" % str(gm.door_left))
	_log("chest at: %s" % gm._chest_pos)
	var first = gm._doors[0].parts[0].node
	var p0: Vector3 = first.global_position
	await _wait(1.5)
	_log("free door 1 moved %.2f m (expect open)" % first.global_position.distance_to(p0))
	var d2 = gm._doors[1].parts[0].node
	var c2: Vector3 = d2.global_position
	me.global_position = gm._doors[1].centre + Vector3(2.0, -1.0, 0)
	await _wait(1.0)
	me.global_position = c2 + Vector3(-2.2, 0, 0)
	await _wait(0.3)
	_log("door 2: player %.1f m away, team door logic running: %s" % [me.global_position.distance_to(c2), d2.is_physics_processing()])
	await _wait(1.5)
	_log("door 2 moved by itself: %.2f m (expect 0, it's a paid door)" % d2.global_position.distance_to(c2))
	if gm._chest_pos != Vector3.INF:
		gm.stats[me.combat_id].money = 5000
		me.global_position = gm._chest_pos + Vector3(0, 0.3, 1.8)
		await _wait(0.5)
		_log("near chest: %s, prompt: '%s'" % [gm._chest_near(me), gm._hud_prompt.text])
		gm._request_chest()
		await _wait(0.2)
		_log("after opening: money %d, chests %d" % [gm.stats[me.combat_id].money, gm.stats[me.combat_id].get("chests", 0)])
		var cam := Camera3D.new()
		level.add_child(cam)
		cam.current = true
		cam.global_position = gm._chest_pos + Vector3(0, 1.8, 3.5)
		cam.look_at(gm._chest_pos + Vector3.UP * 0.5)
		for i in 4: await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/chest_real.png")
	_log("DONE")
	get_tree().quit()

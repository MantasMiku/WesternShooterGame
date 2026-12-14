extends Node
# Throwaway: checks the wave survival update (nav links, doors, spawn choice, terminals). Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
const TARGETS := {
	"R2": Vector3(-51.6, 0.5, -30.8), "R5": Vector3(-75.4, 20.0, -1.0), "R19": Vector3(0.5, 21.5, 13.2),
	"corrW": Vector3(-38.0, 28.5, 15.0), "sideroom": Vector3(-54.75, 28.5, 18.4), "R6": Vector3(-18.4, 34.0, 14.2),
	"R7": Vector3(-62.8, 44.7, 14.9), "bridge": Vector3(-120.0, 68.0, 18.0), "arena": Vector3(-191.3, 75.5, 8.0),
}
var out := PackedStringArray()
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _shot(cam: Camera3D, from: Vector3, at: Vector3, file: String) -> void:
	cam.global_position = from
	cam.look_at(at)
	for i in 4: await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/ws/" + file)
func _ready():
	DirAccess.make_dir_recursive_absolute("res://_probe_delete_me/ws")
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 1, "team": 0, "bots": 0, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(8.0)
	var gm = level.game_mode
	gm.state_left = 9999.0
	var map: RID = level.get_meta("zombie_nav_map", RID())
	out.append("link tops: %d" % level.get_meta("zombie_link_tops", PackedVector3Array()).size())
	out.append("doors: %d  prices %s" % [gm._doors.size(), str(gm.door_left)])
	for d in gm._doors: out.append("  door centre %s parts %d" % [d.centre, d.parts.size()])
	out.append("spawn markers: %s" % str(gm._spawn_points.map(func(e): return e.name)))
	var start: Vector3 = NavigationServer3D.map_get_closest_point(map, Vector3(0, 0, 0))
	for k in TARGETS:
		var tc: Vector3 = NavigationServer3D.map_get_closest_point(map, TARGETS[k])
		var path: PackedVector3Array = NavigationServer3D.map_get_path(map, start, tc, true)
		var end: Vector3 = path[path.size() - 1] if path.size() > 0 else start
		var length := 0.0
		for i in range(1, path.size()): length += path[i].distance_to(path[i - 1])
		out.append("path %s: on_mesh=%s miss=%.2f len=%.1f" % [k, tc.snappedf(0.1), end.distance_to(tc), length])
	# every spawn marker: can a zombie get from it to the start room?
	for sp in gm._spawn_points:
		var a: Vector3 = NavigationServer3D.map_get_closest_point(map, sp.pos)
		var path: PackedVector3Array = NavigationServer3D.map_get_path(map, a, start, true)
		var end: Vector3 = path[path.size() - 1] if path.size() > 0 else a
		out.append("spawn %s: snap %.2f  reaches start: %s" % [sp.name, a.distance_to(sp.pos), end.distance_to(start) < 1.0])
	# spawn choice for players in different places, all doors open
	gm._sync_doors(gm.DOORS.map(func(d): return 0))
	var dummy := Node3D.new()
	level.add_child(dummy)
	var places := {"start": Vector3(0, 0.5, 0), "hall": Vector3(-40, 0.5, -30), "upperR5": Vector3(-75, 20, -1), "corridor": Vector3(-10, 28.5, 15), "arena": Vector3(-190, 75.5, 10)}
	for wk in places:
		var where := [wk, places[wk]]
		dummy.global_position = where[1]
		var counts := {}
		for i in 40:
			var m: Vector3 = gm._choose_spawn_marker(dummy)
			var nm := ""
			for sp in gm._spawn_points:
				if sp.pos == m: nm = sp.name
			counts[nm] = int(counts.get(nm, 0)) + 1
		out.append("near %s -> %s" % [where[0], str(counts)])
	# doors closed again: spawn choice only from open ones
	gm._sync_doors(gm.DOORS.map(func(d): return d.price))
	dummy.global_position = Vector3(-190, 75.5, 10)
	var c2 := {}
	for i in 30:
		var m: Vector3 = gm._choose_spawn_marker(dummy)
		for sp in gm._spawn_points:
			if sp.pos == m: c2[sp.name] = int(c2.get(sp.name, 0)) + 1
	out.append("doors shut, player in arena -> %s" % str(c2))
	# terminals + buying
	var me = gm._me()
	out.append("terminals: %d" % gm._terminals.size())
	for t in gm._terminals:
		out.append("  %s at %s facing %s" % [t.name, t.global_position, t.facing])
	if me and gm._terminals.size() > 0:
		me.global_position = gm._terminals[0].use_point() + Vector3.UP * 0.2
		await _wait(0.5)
		gm.stats[me.combat_id].money = 800
		gm._request_upgrade("mag")
		gm._request_upgrade("mag")
		gm._request_upgrade("mag")
		out.append("after buying: money %d mag %d (expect 800-250-500=50, mag 2)" % [gm.stats[me.combat_id].money, gm.stats[me.combat_id].mag])
		me.global_position = Vector3(0, 0.5, 0)
		await _wait(0.3)
		gm.stats[me.combat_id].money = 5000
		gm._request_upgrade("rate")
		out.append("buying away from terminal: rate %d (expect 0)" % gm.stats[me.combat_id].rate)
		# open the window for a screenshot
		me.global_position = gm._terminals[0].use_point() + Vector3.UP * 0.2
		await _wait(0.3)
		gm._open_menu()
	var f := FileAccess.open("res://_probe_delete_me/ws_check.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
	await _wait(0.5)
	get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/ws/menu.png")
	gm._close_menu()
	# pictures
	var cam := Camera3D.new()
	level.add_child(cam)
	cam.current = true
	for t in gm._terminals:
		var fp: Vector3 = t.global_position + t.facing * 2.6 + Vector3.UP * 1.7
		await _shot(cam, fp, t.global_position + Vector3.UP * 0.8, "term_%s.png" % t.name)
	await _shot(cam, Vector3(-24, 30.2, 15.5), Vector3(-24, 29.3, 7), "v_upper4.png")
	await _shot(cam, Vector3(-48.5, 30.0, 10.5), Vector3(-55, 29.5, 16), "v_sideroom.png")
	await _shot(cam, Vector3(-196, 77.2, 27), Vector3(-204.7, 76.5, 34), "v_arena_room.png")
	get_tree().quit()

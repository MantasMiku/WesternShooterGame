extends Node
# Throwaway: do zombies follow a player through the new navigation links? Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var out := PackedStringArray()
var me
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _process(_d):
	if me and is_instance_valid(me): me.health = me.max_health
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 1, "team": 0, "bots": 0, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(8.0)
	var gm = level.game_mode
	gm.state_left = 9999.0
	me = gm._me()
	me.input_enabled = false
	# [name, player position, zombie start]
	var tests := [
		["bridge stairs->arena", Vector3(-185, 76, 12), Vector3(-106, 64, 18)],
	]
	var zid := 9000
	for t in tests:
		me.global_position = t[1]
		me.velocity = Vector3.ZERO
		await _wait(0.5)
		zid += 1
		var sp: Vector3 = NavigationServer3D.map_get_closest_point(level.get_meta("zombie_nav_map"), t[2]) + Vector3.UP * 0.3
		gm._z_spawn(zid, "runner", 1, sp, false)
		var z = gm._zombies.get(zid)
		var line := "%s:" % t[0]
		var best := INF
		for s in 45:
			await _wait(1.0)
			if !is_instance_valid(z) or z.is_dead: line += " (dead)"; break
			me.global_position = t[1]
			var d: float = z.global_position.distance_to(me.global_position)
			best = minf(best, d)
			if s < 0:
				var nc: Vector3 = z._next_corner()
				line += "\n   t%d pos %s vel %s floor %s corner %s path %d/%d" % [s, z.global_position.snappedf(0.01), z.velocity.snappedf(0.01), z.is_on_floor(), nc.snappedf(0.01), z._path_i, z._path.size()]
			if d < 2.5: line += "  REACHED in %ds" % (s + 1); break
		out.append(line + "  (closest %.1f, zombie at %s)" % [best, z.global_position.snappedf(0.1) if is_instance_valid(z) else Vector3.ZERO])
		if is_instance_valid(z): gm._z_kill(zid)
	var f := FileAccess.open("res://_probe_delete_me/zchase.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
	get_tree().quit()

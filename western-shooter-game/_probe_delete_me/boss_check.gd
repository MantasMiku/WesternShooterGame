extends Node
# Throwaway: pickups count + a boss brute walking out of a dead end. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var out := PackedStringArray()
var me
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _process(_d):
	if me and is_instance_valid(me): me.health = me.max_health
func _log(s: String) -> void:
	out.append(s)
	var f := FileAccess.open("res://_probe_delete_me/boss_check.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 2, "team": 0, "bots": 0, "host_port": 9961, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.3)
	get_tree().current_scene = level
	await _wait(8.0)
	var gm = level.game_mode
	gm.state_left = 9999.0
	me = gm._me()
	me.input_enabled = false
	var n := 0
	for c in gm.get_children():
		if String(c.name).begins_with("Pickup"): n += 1
	_log("pickups in the level: %d" % n)
	# [name, zombie start (a dead end), player spot]
	var tests := [
		["Upper3 dead end", Vector3(-2.5, 29, 8.5), Vector3(-9, 28.6, 15)],
		["SideRoom pocket", Vector3(-54.75, 29, 18.44), Vector3(-40, 28.6, 15)],
	]
	var zid := 8800
	for t in tests:
		me.global_position = t[2]
		await _wait(0.4)
		zid += 1
		gm._z_spawn(zid, "brute", 6, t[1], true)
		var z = gm._zombies.get(zid)
		await _wait(0.2)
		var hb = z.get_node_or_null("HitBody")
		var line := "%s: boss brute scale %.2f body r %.2f h %.2f, hit body %s" % [t[0], z._scale, z._shape.shape.radius, z._shape.shape.height, hb != null]
		var reached := false
		for s in 35:
			await _wait(1.0)
			me.global_position = t[2]
			if z.global_position.distance_to(me.global_position) < 3.5:
				line += "  REACHED player in %ds" % (s + 1)
				reached = true
				break
		if !reached: line += "  NOT reached, zombie at %s" % z.global_position.snappedf(0.1)
		_log(line)
		gm._z_kill(zid)
	_log("DONE")
	get_tree().quit()

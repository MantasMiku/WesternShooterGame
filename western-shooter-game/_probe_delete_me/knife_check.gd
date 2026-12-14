extends Node
# Throwaway: tests the wave survival abilities, chest and upgrades for every class. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var out := PackedStringArray()
var level
var gm
var me
var keep_alive := true
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _process(_d):
	if keep_alive and me and is_instance_valid(me) and me.health < 30: me.health = 30
func _shot(file: String) -> void:
	for i in 3: await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/ab/" + file)
func _log(s: String) -> void:
	out.append(s)
	var f := FileAccess.open("res://_probe_delete_me/knife_check.txt", FileAccess.WRITE)
	f.store_string("\n".join(out))
	f.close()
func _start(cls: int, port: int) -> void:
	level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": cls, "team": 0, "bots": 0, "host_port": port, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child(level)
	get_tree().current_scene = level
	await _wait(7.0)
	gm = level.game_mode
	gm.state_left = 9999.0
	me = gm._me()
	gm.stats[me.combat_id].money = 50000
func _stop() -> void:
	me = null
	level.queue_free()
	await _wait(0.5)
	if multiplayer.multiplayer_peer: multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null
	await _wait(0.5)
func _buy(keys: Array) -> void:
	me.global_position = gm._terminals[0].use_point() + Vector3.UP * 0.3
	await _wait(0.4)
	for k in keys: gm._request_upgrade(k)
	await _wait(0.3)
func _zombie_ahead(dist: float, kind := "walker") -> Node:
	var cam := get_viewport().get_camera_3d()
	var f: Vector3 = -cam.global_basis.z
	f.y = 0
	var pos: Vector3 = me.global_position + f.normalized() * dist + Vector3.UP * 0.3
	var zid := 7000 + randi() % 1000
	gm._z_spawn(zid, kind, 1, pos, false)
	await _wait(0.2)
	return gm._zombies.get(zid)
func _face(dir: Vector3) -> void:
	me.rotation.y = atan2(-dir.x, -dir.z)
	var head = me.get_node_or_null("HeadOriginalPosition/Head")
	if head: head.rotation.x = 0.0
func _ready():
	DirAccess.make_dir_recursive_absolute("res://_probe_delete_me/ab")
	await _wait(0.2)
	# ---------- OUTLAW ----------
	await _start(4, 9914)
	_log("OUTLAW class_of=%s" % gm.class_of(me))
	await _buy(["ab_knives", "ab_invisible"])
	me.global_position = Vector3(-40, 1.0, -30)
	await _wait(0.6)
	_face(Vector3(-1, 0, 0))
	await _wait(0.2)
	var z2 = await _zombie_ahead(7.0, "brute")
	z2.set_physics_process(false)
	var rev = gm._abilities._revolvers(me)
	var ammo0: int = rev.ammo + rev.reserve
	var zhp2: int = z2.health
	var cam := get_viewport().get_camera_3d()
	cam.look_at(z2.global_position + Vector3.UP * 1.0)
	me.weapon_manager.select_weapon(2)
	await _wait(0.5)
	var knife_w = me.weapon_manager.weapons[2]
	_log("  melee: %s, thrower meta: %s" % [knife_w.weapon_name, me.has_meta("knife_thrower")])
	knife_w._fire()
	await _shot("knife.png")
	await _wait(0.8)
	_log("  knife: rounds %d -> %d, brute hp %d -> %s" % [ammo0, rev.ammo + rev.reserve, zhp2, str(z2.health) if is_instance_valid(z2) else "dead"])
	_log("DONE")
	get_tree().quit()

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
	var f := FileAccess.open("res://_probe_delete_me/ab_check.txt", FileAccess.WRITE)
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
	# ---------- MEDIC ----------
	await _start(1, 9911)
	_log("MEDIC class_of=%s" % gm.class_of(me))
	await _buy(["ab_heal_circle", "ab_overcharge", "damage", "speed", "damage"])
	var s: Dictionary = gm.stats[me.combat_id]
	_log("  bought: heal_circle=%s overcharge=%s damage=%d speed=%d money=%d" % [s.get("ab_heal_circle"), s.get("ab_overcharge"), s.damage, s.speed, s.money])
	_log("  multipliers: base_damage=%.2f base_speed=%.2f damage_mult=%.2f" % [me.base_damage_multiplier, me.base_speed_multiplier, me.damage_multiplier])
	gm._request_upgrade("ab_charge")
	_log("  buying another class's ability: ab_charge=%s (expect null)" % gm.stats[me.combat_id].get("ab_charge"))
	gm._open_menu()
	await _shot("menu_medic2.png")
	_log("menu shot")
	get_tree().quit()
	await _shot("menu_medic.png")
	gm._close_menu()
	keep_alive = false
	me.health = 60
	await _wait(2.6)
	_log("  heal circle: hp 60 -> %d after 2.6 s (expect ~68)" % me.health)
	keep_alive = true
	await _wait(1.2)
	await _shot("ring_medic.png")
	gm._abilities._request_ult(me.combat_id)
	await _wait(0.3)
	_log("  overcharge on self (alone): dmg x%.1f speed x%.1f taken x%.2f" % [me.ability_damage_mult, me.ability_speed_mult, me.ability_damage_taken])
	var od: Array = me.outgoing_damage(10.0)
	_log("  outgoing 10 -> %d (expect 10*1.2*2 = 24)" % od[0])
	gm._abilities._request_ult(me.combat_id)
	_log("  second ult straight away blocked by cooldown: %s" % (gm._abilities._ult_ready.get(me.combat_id, 0.0) > Time.get_ticks_msec() / 1000.0))
	await _shot("overcharge.png")
	await _stop()
	# ---------- SHERIFF ----------
	await _start(2, 9912)
	_log("SHERIFF class_of=%s" % gm.class_of(me))
	await _buy(["ab_charge", "ab_absolute_unit"])
	me.global_position = Vector3(-40, 1.0, -30)
	await _wait(0.6)
	_face(Vector3(-1, 0, 0))
	await _wait(0.2)
	var z = await _zombie_ahead(5.0)
	var zhp: int = z.health
	var zpos: Vector3 = z.global_position
	var mpos: Vector3 = me.global_position
	gm._abilities._use_ability(me)
	await _wait(0.6)
	_log("  charge: moved %.1f m, zombie hp %d -> %s, zombie pushed %.1f m" % [me.global_position.distance_to(mpos), zhp, str(z.health) if is_instance_valid(z) else "dead", z.global_position.distance_to(zpos) if is_instance_valid(z) else -1.0])
	var mh: int = me.max_health
	gm._abilities._request_ult(me.combat_id)
	await _wait(0.3)
	_log("  absolute unit: max hp %d -> %d, taken x%.2f, taunter_near(10 m)=%s" % [mh, me.max_health, me.ability_damage_taken, gm._abilities.taunter_near(me.global_position + Vector3(10, 0, 0)) == me])
	var hp0: int = me.health
	me.receive_damage(40, 0, "Zombie")
	_log("  40 zombie damage during unit -> lost %d (expect 20)" % (hp0 - me.health))
	# dual wield test on the rifle
	gm.stats[me.combat_id]["x_dual"] = 1
	gm.stats[me.combat_id]["x_crit"] = 1
	gm._send_levels(me.combat_id)
	await _wait(0.3)
	var rifle = me.weapon_manager.weapons[0]
	_log("  dual: rifle mag %d (base %s) cooldown %.3f (base %s) copy=%s crit_chance=%.2f" % [rifle.mag_size, rifle.get_meta("wave_base_mag_size"), rifle.fire_cooldown, rifle.get_meta("wave_base_fire_cooldown"), rifle.viewmodel.get_node_or_null("DualCopy") != null, me.crit_chance])
	var crits := 0
	for i in 1000:
		if me.outgoing_damage(10.0)[1]: crits += 1
	_log("  crits in 1000 hits: %d (expect ~100)" % crits)
	await _shot("dual_sheriff.png")
	await _stop()
	# ---------- BOMBER ----------
	await _start(3, 9913)
	_log("BOMBER class_of=%s" % gm.class_of(me))
	var dyn = me.weapon_manager.weapons[0]
	var r0: float = dyn.explosion_radius
	var db0: float = me.death_blast_radius
	await _buy(["ab_big_blast", "ab_blast_resist"])
	_log("  big blast: dynamite radius %.2f -> %.2f, death blast %.2f -> %.2f" % [r0, dyn.explosion_radius, db0, me.death_blast_radius])
	var hp1: int = me.health
	me.receive_damage(50, 0, "Dynamite")
	_log("  blast resist: 50 dynamite damage -> lost %d (expect 15)" % (hp1 - me.health))
	await _stop()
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
	gm._abilities._use_ability(me)
	await _shot("knife.png")
	await _wait(0.8)
	_log("  knife: rounds %d -> %d, brute hp %d -> %s" % [ammo0, rev.ammo + rev.reserve, zhp2, str(z2.health) if is_instance_valid(z2) else "dead"])
	gm._abilities._request_ult(me.combat_id)
	await _wait(0.3)
	_log("  invisible: is_invisible=%s nearest_living_player=%s" % [gm._abilities.is_invisible(me.combat_id), gm.nearest_living_player(me.global_position)])
	await _shot("invisible.png")
	gm.stats[me.combat_id]["x_dual"] = 1
	gm._send_levels(me.combat_id)
	await _wait(0.2)
	_log("  dual for outlaw ignored: revolver mag %d (base %s)" % [rev.mag_size, rev.get_meta("wave_base_mag_size", rev.mag_size)])
	# heal on kill
	gm.stats[me.combat_id]["x_heal_kill"] = 1
	keep_alive = false
	me.health = 50
	var z3 = await _zombie_ahead(4.0)
	gm.zombie_killed(z3, me.combat_id)
	await _wait(0.3)
	_log("  heal on kill: hp 50 -> %d (expect 52)" % me.health)
	keep_alive = true
	# chest (a stand-in chest node, the real one needs a FuncGodot rebuild)
	var fake := Node3D.new()
	fake.name = "entity_1_func_chest"
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1.5, 1, 1)
	mi.mesh = bm
	fake.add_child(mi)
	level.get_node("FuncGodotMap").add_child(fake)
	fake.global_position = me.global_position + Vector3(0, 0.5, 2.0)
	gm._build_chest()
	await _wait(0.3)
	var prices := []
	var res := {}
	gm.stats[me.combat_id].money = 1000000
	for i in 25:
		var before: Dictionary = gm.stats[me.combat_id].duplicate()
		prices.append(gm.chest_price(before))
		gm._request_chest()
		var after: Dictionary = gm.stats[me.combat_id]
		for k in after:
			if typeof(after[k]) == TYPE_INT and k != "money" and k != "chests" and int(after[k]) > int(before.get(k, 0)):
				res[k] = int(res.get(k, 0)) + 1
	_log("  chest prices: %s" % str(prices.slice(0, 6)))
	_log("  chest results over 25 opens: %s" % str(res))
	await _shot("chest.png")
	_log("DONE")
	get_tree().quit()

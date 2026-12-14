extends Node
## Wave Survival: the class abilities players buy at the upgrade terminals (wave_survival.gd
## CLASS_ABILITIES says who can buy what; the stats say who has what: "ab_<key>" = 1).
##
##   Medic    HEAL CIRCLE (passive)     - every second heals you and allies within 7 m.
##            OVERCHARGE  (ultimate, X) - aim at an ally: 2x damage, 2x speed, 25% less damage
##                                        taken for 8 s.
##   Bomber   BIGGER BLASTS, BLAST RESISTANCE (passives) - done in wave_survival._apply_levels.
##   Sheriff  CHARGE      (ability, Q)  - dash forward, hitting and throwing back zombies.
##            ABSOLUTE UNIT (ultimate, X) - every zombie within 20 m goes for him; +100 HP and
##                                        50% less damage taken for 10 s.
##   Outlaw   KNIFE THROWING (replaces his melee) - the bowie knife is thrown instead of stabbing:
##                                        1 revolver round each, no reload (melee_weapon.gd asks
##                                        the "knife_thrower" meta we put on the player).
##            INVISIBLE   (ultimate, X) - zombies ignore him for 8 s.
##
## Who does what (same split as the weapons): Q abilities run on the player's own peer and send
## receive_damage / receive_knockback to the server like a gun does. Ultimates are asked for
## from the server (_request_ult), which checks the purchase and the cooldown, then tells the
## right peer to apply the buff (_apply_buff) and everyone to show it (_fx). Zombie targeting
## (taunt, invisible) is read by wave_survival.nearest_living_player on the server.
## A child of the wave_survival node on every peer (named "Abilities").

const HEAL_CIRCLE_RADIUS := 7.0
const HEAL_CIRCLE_HP := 4
const HEAL_CIRCLE_EVERY := 1.0
const OVERCHARGE_TIME := 8.0
const OVERCHARGE_COOLDOWN := 60.0
const OVERCHARGE_RANGE := 35.0
const CHARGE_TIME := 0.35
const CHARGE_SPEED := 20.0
const CHARGE_DAMAGE := 60.0
const CHARGE_RADIUS := 1.8
const CHARGE_PUSH := 14.0
const CHARGE_COOLDOWN := 8.0
const UNIT_TIME := 10.0
const UNIT_COOLDOWN := 70.0
const UNIT_RADIUS := 20.0
const UNIT_HP := 100
const KNIFE_DAMAGE := 90.0
const KNIFE_SPEED := 38.0
const KNIFE_GRAVITY := 6.0
const INVIS_TIME := 8.0
const INVIS_COOLDOWN := 60.0
## Which ultimate each class has (key without "ab_"), its length and cooldown.
const ULTS := {
	"Medic": {key = "overcharge", time = OVERCHARGE_TIME, cooldown = OVERCHARGE_COOLDOWN},
	"Sheriff": {key = "absolute_unit", time = UNIT_TIME, cooldown = UNIT_COOLDOWN},
	"Gunslinger": {key = "invisible", time = INVIS_TIME, cooldown = INVIS_COOLDOWN},
}

var gm: Node   # wave_survival.gd
# Server
var _ult_ready := {}      # combat id -> time the ultimate can be used again
var _taunt := {}          # combat id -> Absolute Unit ends at
var _invisible := {}      # combat id -> invisibility ends at
var _heal_left := HEAL_CIRCLE_EVERY
# Owner of a player (buffs are applied where the player is simulated)
var _buffs := {}          # combat id -> {kind: ends at}
# Local player
var _q_ready := 0.0
var _x_ready := 0.0
var _charge_left := 0.0
var _charge_dir := Vector3.ZERO
var _charge_hit := {}
# Everyone
var _knives: Array = []   # {node, vel, life, real (does damage)}
var _fx_nodes: Array = [] # {node, ends, kind, id}
var _ring_check := 0.0
var _hud: Label
var _tint: ColorRect


func _ready() -> void:
	gm = get_parent()
	process_physics_priority = 50   # after the players moved (the charge sets velocity for the next step)
	_ensure_key("ability", KEY_Q)
	_ensure_key("ultimate", KEY_X)
	if gm.level.get("is_dedicated_server"): return
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	_tint = ColorRect.new()
	_tint.set_anchors_preset(Control.PRESET_FULL_RECT)
	_tint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tint.color = Color(0.45, 0.3, 1.0, 0.16)
	_tint.visible = false
	layer.add_child(_tint)
	_hud = Label.new()
	_hud.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	_hud.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_hud.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_hud.offset_bottom = -70
	_hud.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hud.add_theme_font_size_override("font_size", 20)
	_hud.add_theme_constant_override("outline_size", 6)
	_hud.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	layer.add_child(_hud)


func _ensure_key(action: String, key: Key) -> void:
	if InputMap.has_action(action): return
	InputMap.add_action(action)
	var ev := InputEventKey.new()
	ev.physical_keycode = key
	InputMap.action_add_event(action, ev)


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


func _has(p: Node, key: String) -> bool:
	return p != null and gm.has_perk(p.combat_id, "ab_" + key)


func _player(id: int) -> Node:
	return gm.level.get_node_or_null(str(id))


# --- Zombie targeting (server, asked by wave_survival.nearest_living_player) ----------------------

## A Sheriff in Absolute Unit within UNIT_RADIUS of `from`, or null.
func taunter_near(from: Vector3) -> Node3D:
	var now := _now()
	for id in _taunt:
		if now >= float(_taunt[id]): continue
		var p = _player(id)
		if p and !p.is_dead and p.global_position.distance_to(from) <= UNIT_RADIUS: return p
	return null


func is_invisible(id: int) -> bool:
	return _now() < float(_invisible.get(id, 0.0))


# --- Every frame ------------------------------------------------------------------------------------

func _process(delta: float) -> void:
	var now := _now()
	if multiplayer.is_server(): _heal_circles(delta)
	_tick_buffs(now)
	_tick_fx(now)
	_ring_check -= delta
	if _ring_check <= 0.0:
		_ring_check = 0.5
		_update_rings()
	var me = gm._me()
	if me == null or gm.level.get("is_dedicated_server"): return
	# Knife Throwing: the Outlaw's melee weapon throws (see melee_weapon.gd _fire).
	var throws: bool = gm.class_of(me) == "Gunslinger" and _has(me, "knives")
	if throws and !me.has_meta("knife_thrower"): me.set_meta("knife_thrower", _throw_knife.bind(me))
	elif !throws and me.has_meta("knife_thrower"): me.remove_meta("knife_thrower")
	if !me.is_dead and me.input_enabled and !me.frozen and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if Input.is_action_just_pressed("ability"): _use_ability(me)
		if Input.is_action_just_pressed("ultimate"): _use_ultimate(me)
	_update_hud(me, now)


func _physics_process(delta: float) -> void:
	_tick_charge(delta)
	_tick_knives(delta)


# --- Q: Charge (Sheriff) - on the player's own peer -----------------------------

func _use_ability(me: Node) -> void:
	var cls: String = gm.class_of(me)
	if _now() < _q_ready: return
	if cls == "Sheriff" and _has(me, "charge"):
		_q_ready = _now() + CHARGE_COOLDOWN
		var cam := get_viewport().get_camera_3d()
		var fwd: Vector3 = -cam.global_basis.z if cam else -me.global_basis.z
		fwd.y = 0.0
		_charge_dir = fwd.normalized()
		_charge_left = CHARGE_TIME
		_charge_hit.clear()
		_send_fx(me.combat_id, "charge", CHARGE_TIME + 0.2)


func _tick_charge(delta: float) -> void:
	if _charge_left <= 0.0: return
	var me = gm._me()
	if me == null or me.is_dead:
		_charge_left = 0.0
		return
	_charge_left -= delta
	me.velocity.x = _charge_dir.x * CHARGE_SPEED
	me.velocity.z = _charge_dir.z * CHARGE_SPEED
	for zid in gm._zombies:
		var z = gm._zombies[zid]
		if !is_instance_valid(z) or z.is_dead or _charge_hit.has(zid): continue
		var off: Vector3 = z.global_position - me.global_position
		if Vector2(off.x, off.z).length() > CHARGE_RADIUS or absf(off.y) > 2.0: continue
		_charge_hit[zid] = true
		var od: Array = me.outgoing_damage(CHARGE_DAMAGE)
		z.receive_damage.rpc_id(1, od[0], me.combat_id, "Charge")
		var away := Vector3(off.x, 0, off.z).normalized() if Vector2(off.x, off.z).length() > 0.1 else _charge_dir
		z.receive_knockback.rpc_id(1, (away * 0.6 + _charge_dir * 0.4).normalized() * CHARGE_PUSH + Vector3.UP * 4.0)
		me.report_damage_dealt(od[0], z.global_position + Vector3.UP * 1.2, false, od[1])


## The Outlaw's revolvers (the first gun with a magazine).
func _revolvers(me: Node) -> Node:
	var wm = me.get("weapon_manager")
	if wm == null: return null
	for w in wm.weapons:
		if is_instance_valid(w) and w.get("mag_size") != null and w.get("damage_per_pellet") != null: return w
	return null


## Called by the bowie knife's attack (the melee weapon's own cooldown spaces the throws).
func _throw_knife(me: Node) -> bool:
	var w := _revolvers(me)
	if w == null: return false
	# Costs one round: spare ammo first, then the magazine. No reload ever.
	if int(w.reserve) > 0: w.reserve -= 1
	elif int(w.ammo) > 0: w.ammo -= 1
	else:
		gm._toast("No ammo for knives", Color(0.9, 0.5, 0.4))
		return false
	w.manager.weapon_status_changed.emit(w)
	var cam := get_viewport().get_camera_3d()
	var start: Vector3 = cam.global_position + (-cam.global_basis.z) * 0.6 + cam.global_basis.x * 0.2 - cam.global_basis.y * 0.15
	var vel: Vector3 = -cam.global_basis.z * KNIFE_SPEED + Vector3.UP * 1.0
	_spawn_knife(start, vel, true, int(w.hit_mask))
	for id in multiplayer.get_peers():
		if id != multiplayer.get_unique_id(): _knife_fx.rpc_id(id, start, vel)
	return true


## Other peers: the same knife flying, just for the looks.
@rpc("any_peer", "call_remote", "unreliable")
func _knife_fx(start: Vector3, vel: Vector3) -> void:
	_spawn_knife(start, vel, false, 0b01)


func _spawn_knife(start: Vector3, vel: Vector3, real: bool, mask: int) -> void:
	if gm.level.get("is_dedicated_server") and !real: return
	var knife := Node3D.new()
	var blade := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(0.025, 0.06, 0.26)
	var steel := StandardMaterial3D.new()
	steel.albedo_color = Color(0.82, 0.84, 0.88)
	steel.metallic = 0.9
	steel.roughness = 0.25
	bm.material = steel
	blade.mesh = bm
	blade.position.z = -0.1
	knife.add_child(blade)
	var handle := MeshInstance3D.new()
	var hm := BoxMesh.new()
	hm.size = Vector3(0.035, 0.045, 0.13)
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.35, 0.2, 0.1)
	hm.material = wood
	handle.mesh = hm
	handle.position.z = 0.09
	knife.add_child(handle)
	gm.add_child(knife)
	knife.global_position = start
	_knives.append({node = knife, vel = vel, life = 2.5, real = real, mask = mask | 0b100, stuck = false})


func _tick_knives(delta: float) -> void:
	if _knives.is_empty(): return
	var space := get_viewport().get_world_3d().direct_space_state
	var me = gm._me()
	for k in _knives.duplicate():
		var n: Node3D = k.node
		k.life -= delta
		if k.life <= 0.0 or !is_instance_valid(n):
			if is_instance_valid(n): n.queue_free()
			_knives.erase(k)
			continue
		if k.stuck: continue
		k.vel += Vector3.DOWN * KNIFE_GRAVITY * delta
		var from := n.global_position
		var to: Vector3 = from + k.vel * delta
		var q := PhysicsRayQueryParameters3D.create(from, to, k.mask)
		q.collide_with_areas = true
		if me: q.exclude = [me.get_rid()]
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			n.look_at_from_position(to, to + k.vel, Vector3.UP)
			n.rotate_object_local(Vector3.RIGHT, -k.life * 25.0)   # tumbling
			continue
		n.global_position = hit.position
		k.stuck = true
		k.life = minf(k.life, 1.5)
		if !k.real or me == null: continue
		var target = hit.collider
		if target and target.has_meta("damage_owner"): target = target.get_meta("damage_owner")
		var head := false
		if target is Area3D:
			head = true
			while target and !target.has_method("receive_damage"): target = target.get_parent()
		if target and target.has_method("receive_damage") and target != me and !(me.is_teammate(target)):
			var od: Array = me.outgoing_damage(KNIFE_DAMAGE * (2.0 if head else 1.0))
			target.receive_damage.rpc_id(target.get_multiplayer_authority(), od[0], me.combat_id, "Throwing knife")
			me.report_damage_dealt(od[0], hit.position, false, head or od[1])
			n.queue_free()
			_knives.erase(k)


# --- X: ultimates -----------------------------------------------------------------------------------

func _use_ultimate(me: Node) -> void:
	var cls: String = gm.class_of(me)
	if !ULTS.has(cls) or !_has(me, ULTS[cls].key): return
	if _now() < _x_ready:
		gm._toast("Ultimate ready in %ds" % ceili(_x_ready - _now()), Color(0.8, 0.8, 0.8))
		return
	var target: int = me.combat_id
	if cls == "Medic":
		target = _overcharge_target(me)
		if target == 0:
			gm._toast("Aim at an ally to Overcharge", Color(1.0, 0.75, 0.2))
			return
	_request_ult.rpc_id(1, target)


## The ally under the crosshair (or the one closest to it, within 12 degrees). Alone in the
## game: yourself.
func _overcharge_target(me: Node) -> int:
	var cam := get_viewport().get_camera_3d()
	if cam == null: return 0
	var fwd: Vector3 = -cam.global_basis.z
	var best := 0
	var best_dot := cos(deg_to_rad(12.0))
	var others := 0
	for p in gm.level._players():
		if p == me or p.is_dead: continue
		others += 1
		var to: Vector3 = (p.global_position + Vector3.UP * 1.0) - cam.global_position
		if to.length() > OVERCHARGE_RANGE: continue
		var d := fwd.dot(to.normalized())
		if d > best_dot:
			var q := PhysicsRayQueryParameters3D.create(cam.global_position, p.global_position + Vector3.UP * 1.0, 0b01)
			if get_viewport().get_world_3d().direct_space_state.intersect_ray(q).is_empty():
				best_dot = d
				best = p.combat_id
	if best == 0 and others == 0: return me.combat_id
	return best


## Player -> server: use my ultimate (on `target`: the ally for Overcharge, else myself).
@rpc("any_peer", "call_local", "reliable")
func _request_ult(target: int) -> void:
	if !multiplayer.is_server(): return
	var id := multiplayer.get_remote_sender_id()
	if id == 0: id = multiplayer.get_unique_id()
	var p = _player(id)
	if p == null or p.is_dead: return
	var cls: String = gm.class_of(p)
	if !ULTS.has(cls) or !_has(p, ULTS[cls].key): return
	var now := _now()
	if now < float(_ult_ready.get(id, 0.0)): return
	var u: Dictionary = ULTS[cls]
	var t = p
	if cls == "Medic":
		t = _player(target)
		if t == null or t.is_dead or t.global_position.distance_to(p.global_position) > OVERCHARGE_RANGE + 5.0: return
	else:
		target = id
	_ult_ready[id] = now + float(u.cooldown)
	match u.key:
		"absolute_unit": _taunt[id] = now + float(u.time)
		"invisible": _invisible[id] = now + float(u.time)
	var owner_peer: int = t.get_multiplayer_authority()
	if owner_peer == multiplayer.get_unique_id(): _apply_buff(target, u.key, u.time)
	else: _apply_buff.rpc_id(owner_peer, target, u.key, u.time)
	gm._to_all_node(self, "_fx", [target, u.key, u.time])
	if id == multiplayer.get_unique_id(): _ult_used(u.cooldown)
	elif id > 0: _ult_used.rpc_id(id, u.cooldown)
	var text := {"overcharge": "OVERCHARGED by %s!", "absolute_unit": "%s is an ABSOLUTE UNIT!", "invisible": "%s vanished!"}
	var who: String = String(gm.stats.get(id, {}).get("name", "?"))
	gm._to_all("_toast", [text[u.key] % who, gm.CLASS_ABILITIES[cls][1].color])


## Server -> the player who used it: start the cooldown on the HUD.
@rpc("authority", "call_local", "reliable")
func _ult_used(cooldown: float) -> void:
	_x_ready = _now() + cooldown


## Server -> owner of the player: the buff's numbers (damage, speed, damage taken, max health).
@rpc("authority", "call_local", "reliable")
func _apply_buff(id: int, kind: String, seconds: float) -> void:
	var p = _player(id)
	if p == null: return
	if !_buffs.has(id): _buffs[id] = {}
	var b: Dictionary = _buffs[id]
	if kind == "absolute_unit" and !b.has("absolute_unit"):
		p.max_health += UNIT_HP
		p.heal(UNIT_HP)
	b[kind] = _now() + seconds
	_recompute(p, b)


## Owner: ends buffs whose time is up.
func _tick_buffs(now: float) -> void:
	for id in _buffs.keys():
		var b: Dictionary = _buffs[id]
		var p = _player(id)
		if p == null:
			_buffs.erase(id)
			continue
		var changed := false
		for kind in b.keys():
			if now >= float(b[kind]):
				b.erase(kind)
				changed = true
				if kind == "absolute_unit":
					p.max_health -= UNIT_HP
					if p.health > p.max_health:
						p.health = p.max_health
						p.health_changed.emit(p.health)
		if changed: _recompute(p, b)
		if b.is_empty(): _buffs.erase(id)


func _recompute(p: Node, b: Dictionary) -> void:
	var dmg := 1.0
	var spd := 1.0
	var taken := 1.0
	if b.has("overcharge"):
		dmg = 2.0
		spd = 2.0
		taken *= 0.75
	if b.has("absolute_unit"): taken *= 0.5
	p.ability_damage_mult = dmg
	p.ability_speed_mult = spd
	p.ability_damage_taken = taken


# --- Heal circle (server) ---------------------------------------------------------------------------

func _heal_circles(delta: float) -> void:
	_heal_left -= delta
	if _heal_left > 0.0: return
	_heal_left = HEAL_CIRCLE_EVERY
	var players: Array = gm.level._players()
	for m in players:
		if m.is_dead or gm.class_of(m) != "Medic" or !_has(m, "heal_circle"): continue
		for p in players:
			if p.is_dead or p.health >= p.max_health: continue
			if p.global_position.distance_to(m.global_position) > HEAL_CIRCLE_RADIUS: continue
			p.receive_heal.rpc_id(p.get_multiplayer_authority(), HEAL_CIRCLE_HP)


## Everyone: a green ring on the floor around Medics with Heal Circle, gently pulsing.
func _update_rings() -> void:
	if gm.level.get("is_dedicated_server"): return
	for p in gm.level._players():
		var ring: Node3D = p.get_node_or_null("HealCircleRing")
		var want: bool = !p.is_dead and gm.class_of(p) == "Medic" and _has(p, "heal_circle")
		if want and ring == null:
			var mi := MeshInstance3D.new()
			mi.name = "HealCircleRing"
			var tm := TorusMesh.new()
			tm.inner_radius = HEAL_CIRCLE_RADIUS - 0.12
			tm.outer_radius = HEAL_CIRCLE_RADIUS
			tm.rings = 64
			tm.ring_segments = 4
			var mat := StandardMaterial3D.new()
			mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			mat.albedo_color = Color(0.35, 1.0, 0.45, 0.55)
			tm.material = mat
			mi.mesh = tm
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.scale = Vector3(1, 0.15, 1)
			mi.position.y = 0.08
			p.add_child(mi)
			var tw := mi.create_tween().set_loops()
			tw.tween_property(mat, "albedo_color:a", 0.2, 0.5)
			tw.tween_property(mat, "albedo_color:a", 0.55, 0.5)
		elif !want and ring:
			ring.queue_free()


# --- Effects everyone sees ----------------------------------------------------------------------------

## Owner -> server -> everyone, for effects started on the owner's peer (the charge).
func _send_fx(id: int, kind: String, seconds: float) -> void:
	if multiplayer.is_server(): gm._to_all_node(self, "_fx", [id, kind, seconds])
	else: _relay_fx.rpc_id(1, id, kind, seconds)


@rpc("any_peer", "call_remote", "reliable")
func _relay_fx(id: int, kind: String, seconds: float) -> void:
	if multiplayer.is_server() and kind == "charge": gm._to_all_node(self, "_fx", [id, kind, seconds])


@rpc("authority", "call_local", "reliable")
func _fx(id: int, kind: String, seconds: float) -> void:
	if gm.level.get("is_dedicated_server"): return
	var p = _player(id)
	if p == null: return
	var ends := _now() + seconds
	var mine: bool = p == gm._me()
	match kind:
		"overcharge", "absolute_unit", "charge":
			var col := {"overcharge": Color(1.0, 0.7, 0.15), "absolute_unit": Color(1.0, 0.2, 0.15), "charge": Color(0.95, 0.85, 0.6)}[kind] as Color
			var light := OmniLight3D.new()
			light.light_color = col
			light.light_energy = 2.0
			light.omni_range = 3.5
			light.position = Vector3(0, 1.0, 0)
			p.add_child(light)
			_fx_nodes.append({node = light, ends = ends})
			var parts := CPUParticles3D.new()
			parts.amount = 24 if kind != "charge" else 40
			parts.lifetime = 0.6
			parts.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
			parts.emission_sphere_radius = 0.6
			parts.direction = Vector3.UP
			parts.initial_velocity_min = 0.5
			parts.initial_velocity_max = 1.5
			parts.gravity = Vector3.ZERO
			var pm := SphereMesh.new()
			pm.radius = 0.035
			pm.height = 0.07
			var mat := StandardMaterial3D.new()
			mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			mat.albedo_color = col
			pm.material = mat
			parts.mesh = pm
			parts.position = Vector3(0, 1.0, 0)
			parts.visible = !mine   # don't fill your own screen with sparks
			p.add_child(parts)
			_fx_nodes.append({node = parts, ends = ends})
		"invisible":
			if mine:
				_tint.visible = true
				_fx_nodes.append({node = null, ends = ends, tint = true})
			else:
				_set_see_through(p, true)
				_fx_nodes.append({node = null, ends = ends, ghost = p})


func _tick_fx(now: float) -> void:
	for f in _fx_nodes.duplicate():
		if now < float(f.ends): continue
		_fx_nodes.erase(f)
		if f.node and is_instance_valid(f.node): f.node.queue_free()
		if f.get("tint"): _tint.visible = false
		var g = f.get("ghost")
		if g and is_instance_valid(g): _set_see_through(g, false)


## Makes a player's body almost invisible (other players' view of an invisible Outlaw).
func _set_see_through(p: Node, on: bool) -> void:
	for g: GeometryInstance3D in p.find_children("*", "GeometryInstance3D", true, false):
		if g.name == "HealCircleRing": continue
		g.transparency = 0.85 if on else 0.0


# --- HUD -----------------------------------------------------------------------------------------------

func _update_hud(me: Node, now: float) -> void:
	if _hud == null: return
	var cls: String = gm.class_of(me)
	var lines := PackedStringArray()
	for a: Dictionary in gm.CLASS_ABILITIES.get(cls, []):
		if !_has(me, a.key): continue
		var t := ""
		match a.key:
			"charge": t = "[Q] CHARGE   " + _cd(_q_ready, now)
			"knives":
				var w := _revolvers(me)
				t = "KNIFE THROWING (melee)   %d rounds" % (int(w.ammo) + int(w.reserve) if w else 0)
			"overcharge", "absolute_unit", "invisible": t = "[X] %s   %s" % [a.title, _cd(_x_ready, now)]
			_: t = a.title
		lines.append(t)
	_hud.text = "\n".join(lines)


static func _cd(ready_at: float, now: float) -> String:
	return "READY" if now >= ready_at else "%ds" % ceili(ready_at - now)

extends CharacterBody3D
## One zombie for Wave Survival. Built completely in code (no scene file), because there can be
## 60 of them at once and they are all the same few boxes.
##
## The three main kinds use imported, animated monster models (models/Characters):
##   walker = THE STRAW REAPER, runner = THE RIBBED HOLLOW, brute = GROG THE BLOATED.
## See MONSTERS below for which file and animations each uses. (If a model can't be loaded, the
## old box zombie is built instead, so the game still works.)
##
## The "spider" kind is also handled here, so it gets all the same networking, damage and death
## handling for free. It looks different (the spider model with its shader walk cycle, see
## Scripts/Creatures/spider.gd), is low and fast, LEAPS at you from a few metres away, and its
## bite poisons you (damage over time, like the Medic's dart).
##
## Who does what (same idea as the rest of the game, see the thesis chapter on authority):
##  - SERVER: runs the brain (pick the nearest living player, walk at them, hit them), owns the
##    health and decides when the zombie dies. wave_survival.gd sends everyone the positions
##    about 15 times a second in ONE packed message for all zombies (cheaper than 60 synchronizers).
##  - CLIENTS: only slide the body smoothly toward the last position they were told (interpolation)
##    and play the walk / attack animation. Their copy still has collision shapes, so the
##    shooter's own hitscan raycast can hit it - exactly like it hits other players.
##
## Weapons don't know zombies exist. They only check `has_method("receive_damage")`, `team`,
## `is_dead`, `head_hitbox`, and send receive_damage / receive_knockback / receive_poison to
## get_multiplayer_authority() - which for a zombie is always the server (peer 1).

## Attacker id the zombies use when they hurt a player. Not a real peer or bot id, so no player
## gets kill credit, and the kill cam just finds "nobody" to look at.
const ZOMBIE_ATTACKER := -999999
## Players are team 0 in co-op; anything else counts as an enemy for is_teammate().
const ZOMBIE_TEAM := -50

## Stats per kind. hp/speed grow a little every wave (see setup()).
const KINDS := {
	"walker": {hp = 60, hp_wave = 12, speed = 2.6, speed_wave = 0.1, speed_max = 4.2, damage = 10, reward = 10, scale = 1.17,
		skin = Color(0.42, 0.58, 0.36), shirt = Color(0.36, 0.27, 0.2), pants = Color(0.22, 0.24, 0.3)},
	"runner": {hp = 40, hp_wave = 8, speed = 5.0, speed_wave = 0.1, speed_max = 7.0, damage = 8, reward = 15, scale = 1.15,
		skin = Color(0.7, 0.72, 0.6), shirt = Color(0.55, 0.12, 0.1), pants = Color(0.3, 0.26, 0.2)},
	"brute": {hp = 300, hp_wave = 50, speed = 2.2, speed_wave = 0.04, speed_max = 3.0, damage = 25, reward = 60, scale = 1.35,
		skin = Color(0.28, 0.4, 0.25), shirt = Color(0.32, 0.18, 0.4), pants = Color(0.18, 0.16, 0.14)},
	"spider": {hp = 35, hp_wave = 7, speed = 5.2, speed_wave = 0.12, speed_max = 7.5, damage = 6, reward = 20, scale = 1.0},
}
## Spider: size of the model (1.0 = 3.6 m leg span) and its special attacks.
const SPIDER_SIZE := 0.42
const SPIDER_POISON := 12.0          ## Extra damage from each bite, dealt over SPIDER_POISON_TIME.
const SPIDER_POISON_TIME := 4.0
const SPIDER_LEAP_MIN := 2.5         ## Leaps when the target is between these distances...
const SPIDER_LEAP_MAX := 6.0
const SPIDER_LEAP_COOLDOWN := 3.0    ## ...at most this often.
const SPIDER_STRIDE := 1.1           ## Model units moved per leg cycle (keeps feet from sliding).
const SpiderLooks = preload("res://Scripts/Creatures/spider.gd")

## Imported monster models. For each kind:
##   path      - the model file
##   height    - how tall it should stand in the game (metres); the model is scaled to fit
##   yaw       - turn so its face points along -Z (Godot's "forward"); these models face +Z
##   ref_speed - movement speed (m/s) at which the walk animation plays at normal speed, so
##               the feet match the ground whatever the zombie's real speed is. Measured from
##               how far each animation's feet travel (at the game size below).
##   walk / idle / attack (list: one is picked at random) / death - animation names
##               (Straw Reaper: Armature_006 is its jog - Armature_005 is a full sprint that
##               looked like running on the spot at zombie speed. Grog: "bite" instead of
##               "attack L/r", which lunge forward so far he looks like he's falling over.)
##   walk_range - optional [start, end] seconds: only this part of the walk animation is looped.
##               Grog's "zombie fat walk" is really a whole routine - a shuffling walk (0-1.08 s),
##               then swings, a lunge, falling flat on the ground and getting back up - so only
##               the walk at the start is used.
##   attack_time - the attack animation is sped up to last about this long (seconds)
##   death_speed - playback speed of the death animation
##   head - where the headshot hitbox goes: a sphere of `radius` metres placed `t` of the way
##          from `bone` (base of the skull) to the average of the `tip` bones (top of the head /
##          the face). It follows the animation, so it's on the head even when the monster
##          leans forward, lunges or bites. (Bone positions measured with a probe, see thesis.)
const MONSTERS := {
	"walker": {path = "res://models/Characters/THE STRAW REAPER– Retro PSX Monster/THE STRAW REAPER new.fbx",
		height = 2.1, yaw = PI, ref_speed = 2.7,
		walk = "Armature_001|Armature_006|mixamo_com|Layer0", idle = "Armature_001|Armature_003|mixamo_com|Layer0",
		attack = ["Armature_001|Armature|mixamo_com|Layer0_002"], attack_time = 0.55,
		death = "Armature_001|Armature_001|mixamo_com|Layer0", death_speed = 3.2,
		head = {bone = "mixamorig_Head", tip = ["mixamorig_HeadTop_End"], t = 0.5, radius = 0.18}},
	"runner": {path = "res://models/Characters/THE RIBBED HOLLOW - Retro PSX Monster/THE RIBBED HOLLOW.glb",
		height = 2.15, yaw = PI, ref_speed = 1.85,
		walk = "run", idle = "idle", attack = ["attack"], attack_time = 0.4,
		death = "death", death_speed = 1.6,
		head = {bone = "Bone.004", tip = ["Bone.007", "Bone.009", "Bone.010", "Bone.011"], t = 0.9, radius = 0.19}},
	"brute": {path = "res://models/Characters/Grog the Bloated – Retro PSX Monster/Grog the Bloated.glb",
		height = 2.4, yaw = PI, ref_speed = 1.0,
		walk = "zombie fat walk", walk_range = [0.0, 1.083], idle = "zombie fat anim idle ", attack = ["zombie fat bite"],
		attack_time = 0.7, death = "zombie fat death", death_speed = 1.0,
		head = {bone = "Bone.004", tip = ["Bone.006"], t = 1.15, radius = 0.22}},
}
## Snappier animation: short cross-fades between animations (seconds).
const BLEND_MOVE := 0.08
const BLEND_ATTACK := 0.03
## Per kind, worked out once from the model's skeleton: {scene, scale, offset}.
static var _monster_info := {}
const ATTACK_RANGE := 1.5        ## Metres (horizontal) at which it can hit you.
## Tallest step (metres) a zombie walks up without jumping. The map's stairs are 0.5 m.
const STEP_HEIGHT := 0.55
## Close to the target with a clear line, zombies stop following the path and go straight at it.
const DIRECT_CHASE_RANGE := 5.0
const ATTACK_COOLDOWN := 1.0     ## Seconds between hits.
const GRAVITY := 20.0
## Bosses (every 3rd wave in Wave Survival): this much bigger, with this much more health and
## damage, and worth this many times the money.
const MAX_BODY_RADIUS := 0.45   ## Collision body never wider than this (navmesh agent radius is 0.5).
const MAX_BODY_HEIGHT := 2.0    ## ...or taller than this (navmesh agent height), whatever the model's size.
const BOSS_SIZE := 1.35
const BOSS_HEALTH := 5.0
const BOSS_DAMAGE := 2.0
const BOSS_REWARD := 5

var zid := 0                     ## Unique number, same on every peer (node name is "Z<zid>").
var kind := "walker"
var team := ZOMBIE_TEAM
var is_dead := false
var health := 60
var max_health := 60
var speed := 2.6
var damage := 10
var reward := 10
var is_boss := false             ## Bigger, tougher, hits harder (set by make_boss before add_child).
var size_mult := 1.0             ## 1.0 normally, BOSS_SIZE for a boss.
var head_hitbox: Area3D          ## Read by hitscan_weapon.gd for headshots.
var game_mode: Node              ## wave_survival.gd (set before add_child).

## Network state for clients (written by wave_survival.gd from the packed state message).
var net_position := Vector3.ZERO
var net_yaw := 0.0
var attacking := false           ## Plays the swing animation (synced as a flag).

# Server brain
var _target: Node3D
var _hit_body: StaticBody3D      # full-size body for weapons when the real one is capped (bosses)
var _think_left := 0.0
var _attack_left := 0.0
var _attack_anim_left := 0.0
var _push := Vector3.ZERO        # separation push from nearby zombies (recomputed when thinking)
var _stuck_for := 0.0
var _progress_left := 1.5          # server: "are we getting anywhere?" check, every 1.5 s
var _progress_from := Vector3.ZERO
var _target_dist := 0.0            # server: flat distance to the target (last frame)
var _hop_left := 0.0               # server: cooldown of the hop up a ledge (navigation link)
var _poison_dps := 0.0
var _poison_left := 0.0
var _poison_by := 0
var _path := PackedVector3Array()   # navigation path to the target (corners around walls, up stairs)
var _path_i := 0                    # the corner of _path we're walking to now
var _stepped_last := false          # stepped up a stair last frame (keeps stair climbing going)

# Looks
var _scale := 1.0
var _model: Node3D
var _leg_l: Node3D
var _leg_r: Node3D
var _arm_l: Node3D
var _arm_r: Node3D
var _anim_t := 0.0
var _last_pos := Vector3.ZERO
var _move_speed := 0.0
var _shape: CollisionShape3D
var _spider_body: MeshInstance3D   # spider kind: the mesh whose legs the shader moves
var _walk_phase := 0.0
var _walk_amount := 0.0
var _leap_left := 1.0              # server: spider leap cooldown
var _rear := 0.0                   # spider: how far the front is raised (attack pose), 0..1
var _anim: AnimationPlayer         # monster models: their animation player
var _attack_anim_until := 0.0      # monster models: attack animation playing until this time
var _was_attacking := false
var _walk_name := ""               # monster models: walk animation actually played (maybe trimmed)
var _head_sk: Skeleton3D           # monster models: skeleton the head hitbox follows
var _head_bone := -1
var _head_tips := PackedInt32Array()
var _head_t := 0.5

## Meshes and materials are shared by every zombie (made once, then reused).
static var _box_cache := {}
static var _mat_cache := {}


## Call before add_child: picks the kind and scales its stats for this wave.
func setup(p_kind: String, wave: int) -> void:
	kind = p_kind if KINDS.has(p_kind) else "walker"
	var k: Dictionary = KINDS[kind]
	max_health = int(k.hp + k.hp_wave * maxi(wave - 1, 0))
	health = max_health
	speed = minf(k.speed + k.speed_wave * wave, k.speed_max) * randf_range(0.9, 1.1)
	damage = k.damage
	reward = k.reward
	_scale = k.scale


## Turns this zombie into a boss. Call after setup() and before add_child (on every peer, so
## everyone sees the same size).
func make_boss() -> void:
	is_boss = true
	size_mult = BOSS_SIZE
	_scale *= BOSS_SIZE
	max_health = int(max_health * BOSS_HEALTH)
	health = max_health
	damage = int(round(damage * BOSS_DAMAGE))
	reward *= BOSS_REWARD
	speed *= 0.92   # a touch slower, so you can see it coming


func _ready() -> void:
	# Layer 2 = the "players" layer, so every weapon's raycast and explosion query finds us.
	# Mask 1 = we only bump into the world (not into players or other zombies - much cheaper,
	# and a horde that can overlap a bit looks fine).
	collision_layer = 0b10
	collision_mask = 0b01
	floor_snap_length = 0.6   # stick to the floor walking DOWN stairs (steps are 0.5 m)
	_shape = CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	if kind == "spider":
		# Low and long: a capsule lying along the body (front to back), legs aren't hittable.
		cap.radius = 0.28 * size_mult
		cap.height = 1.0 * size_mult
		_shape.rotation.x = PI * 0.5
		_shape.position = Vector3(0, 0.3, 0.05) * size_mult
	else:
		# The body for walls and floors is capped at the size the zombie navigation mesh is made
		# for (0.5 m radius, 2 m tall): bosses and brutes LOOK bigger, but a body taller or wider
		# than that got stuck in doorways and dead-end corridors the paths lead through.
		cap.radius = minf(0.38 * _scale, MAX_BODY_RADIUS)
		cap.height = minf(1.8 * _scale, MAX_BODY_HEIGHT)
		_shape.position.y = cap.height * 0.5
		# ...but bullets, knives and melee should still hit the whole big body: a full-size copy
		# on the same layer that only gets hit (it bumps into nothing; "damage_owner" tells the
		# weapons who it belongs to).
		if cap.height < 1.8 * _scale - 0.01 or cap.radius < 0.38 * _scale - 0.01:
			_hit_body = StaticBody3D.new()
			_hit_body.name = "HitBody"
			_hit_body.collision_layer = 0b10
			_hit_body.collision_mask = 0
			_hit_body.set_meta("damage_owner", self)
			var hcs := CollisionShape3D.new()
			var hcap := CapsuleShape3D.new()
			hcap.radius = 0.38 * _scale
			hcap.height = 1.8 * _scale
			hcs.shape = hcap
			hcs.position.y = 0.9 * _scale
			_hit_body.add_child(hcs)
			add_child(_hit_body)
	_shape.shape = cap
	add_child(_shape)
	# Head hitbox: an Area3D on layer 3 (0b100) - same trick as the players' heads.
	head_hitbox = Area3D.new()
	head_hitbox.collision_layer = 0b100
	head_hitbox.collision_mask = 0
	head_hitbox.monitoring = false
	var hs := CollisionShape3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = 0.27 * _scale
	hs.shape = sphere
	head_hitbox.add_child(hs)
	head_hitbox.position.y = 1.62 * _scale
	if kind == "spider":
		sphere.radius = 0.16 * size_mult
		head_hitbox.position = Vector3(0, 0.24, -0.16) * size_mult   # the little head with the eyes and fangs
	add_child(head_hitbox)
	_build_model()
	# The box-model kinds are already sized by _scale; the imported monsters and the spider
	# have their own size, so a boss scales those up here.
	if is_boss and _model and (kind == "spider" or MONSTERS.has(kind)) and !(_model.has_meta("boss_scaled")):
		_model.scale *= BOSS_SIZE
		_model.set_meta("boss_scaled", true)
	_add_body_light()
	net_position = global_position
	_last_pos = global_position
	_think_left = randf() * 0.5   # spread the "thinking" of 60 zombies over different frames


# --- Night visibility ------------------------------------------------------------------------

## Render layer 17: everything drawn for a monster is ALSO on this layer, and its BodyLight lights
## only this layer.
const ENEMY_LIT_LAYER := 1 << 16

## Night maps are dark, so each monster carries a faint warm light that lights ONLY monsters
## (a light's cull mask picks which render layers it affects). You can see what's coming at
## you, but the floor and walls around it don't glow, so it doesn't look like a torch.
## Purely visual: skipped on a dedicated server.
func _add_body_light() -> void:
	if DisplayServer.get_name() == "headless" or _model == null: return
	for g in _model.find_children("*", "GeometryInstance3D", true, false):
		(g as GeometryInstance3D).layers |= ENEMY_LIT_LAYER
	var h: float = MONSTERS[kind].height * size_mult if MONSTERS.has(kind) else 1.8 * _scale
	var light := OmniLight3D.new()
	light.name = "BodyLight"
	light.light_cull_mask = ENEMY_LIT_LAYER
	light.light_color = Color(1.0, 0.9, 0.72)   # warm, like the lamps
	light.light_energy = 0.7
	if is_boss:
		light.light_color = Color(1.0, 0.3, 0.2)   # bosses glow red, so you know which one it is
		light.light_energy = 1.6
	light.light_specular = 0.3
	light.shadow_enabled = false
	light.distance_fade_enabled = true          # far away monsters don't need it
	light.distance_fade_begin = 40.0
	light.distance_fade_length = 10.0
	if kind == "spider":
		light.position = Vector3(0, 0.6, -0.7) * size_mult
		light.omni_range = 1.8 * size_mult
	else:
		# In front of the face and a bit above it: lights the side the players look at.
		light.position = Vector3(0, h * 0.85, -1.1)
		light.omni_range = h * 1.6
	add_child(light)


# --- Model: a handful of boxes, arms stretched forward --------------------------------------

func _build_model() -> void:
	if kind == "spider":
		_model = Node3D.new()
		add_child(_model)
		# A dedicated server draws nothing: keep an empty model node, skip the mesh.
		if DisplayServer.get_name() != "headless":
			var looks := SpiderLooks.build_visual(SPIDER_SIZE)
			_model.add_child(looks)
			_spider_body = looks.get_node("Body")
			_walk_phase = randf() * TAU
		return
	if MONSTERS.has(kind):
		# A dedicated server draws nothing: an empty model node is enough there.
		if DisplayServer.get_name() == "headless":
			_model = Node3D.new()
			add_child(_model)
			return
		if _build_monster(): return
	var k: Dictionary = KINDS[kind]
	_model = Node3D.new()
	_model.scale = Vector3.ONE * _scale
	add_child(_model)
	# Slight forward hunch.
	var body := Node3D.new()
	body.rotation.x = -0.18
	body.position.y = 0.95
	_model.add_child(body)
	_box(body, Vector3(0.5, 0.62, 0.28), Vector3(0, 0.3, 0), k.shirt)              # torso
	var head := _box(body, Vector3(0.32, 0.32, 0.32), Vector3(0, 0.78, -0.05), k.skin)  # head
	head.rotation = Vector3(0.25, 0, randf_range(-0.3, 0.3))   # tilted, a bit broken
	_box(head, Vector3(0.22, 0.05, 0.02), Vector3(0, -0.06, -0.165), Color(0.15, 0.05, 0.05))   # mouth
	_box(head, Vector3(0.06, 0.05, 0.02), Vector3(-0.07, 0.05, -0.165), Color(0.9, 0.85, 0.3), true)   # eyes (glow)
	_box(head, Vector3(0.06, 0.05, 0.02), Vector3(0.07, 0.05, -0.165), Color(0.9, 0.85, 0.3), true)
	# Arms: pivot at the shoulder, pointing forward (-Z) like a classic zombie.
	_arm_l = _limb(body, Vector3(-0.32, 0.55, 0), Vector3(0.14, 0.14, 0.62), Vector3(0, 0, -0.29), k.skin)
	_arm_r = _limb(body, Vector3(0.32, 0.55, 0), Vector3(0.14, 0.14, 0.62), Vector3(0, 0, -0.29), k.skin)
	# Legs: pivot at the hip.
	_leg_l = _limb(_model, Vector3(-0.13, 0.95, 0), Vector3(0.18, 0.95, 0.2), Vector3(0, -0.47, 0), k.pants)
	_leg_r = _limb(_model, Vector3(0.13, 0.95, 0), Vector3(0.18, 0.95, 0.2), Vector3(0, -0.47, 0), k.pants)


## Puts the imported model for this kind in place (scaled, centred on its hips, feet on the
## ground, facing -Z). Returns false if it couldn't be loaded (then the box zombie is used).
func _build_monster() -> bool:
	var info := _get_monster_info(kind)
	if info.is_empty(): return false
	var m: Dictionary = MONSTERS[kind]
	_walk_name = info.walk
	_model = Node3D.new()
	_model.name = "Monster"
	_model.rotation.y = m.yaw
	_model.scale = Vector3.ONE * float(info.scale)
	add_child(_model)
	var inst: Node3D = info.scene.instantiate()
	inst.position = info.offset
	_model.add_child(inst)
	_anim = inst.find_children("*", "AnimationPlayer", true, false).front() if !inst.find_children("*", "AnimationPlayer", true, false).is_empty() else null
	if _anim:
		_anim.play(m.idle)
		_anim.seek(randf() * _anim.current_animation_length)   # not all in step
	_setup_head_follow(inst, m)
	return true


## Monster models: size the head hitbox for this monster and remember which bones it follows.
func _setup_head_follow(inst: Node, m: Dictionary) -> void:
	if !m.has("head") or head_hitbox == null: return
	var skels := inst.find_children("*", "Skeleton3D", true, false)
	if skels.is_empty(): return
	var sk: Skeleton3D = skels[0]
	var h: Dictionary = m.head
	_head_bone = sk.find_bone(h.bone)
	_head_tips = PackedInt32Array()
	for t in h.tip:
		var i := sk.find_bone(t)
		if i >= 0: _head_tips.append(i)
	if _head_bone < 0 or _head_tips.is_empty():
		push_warning("zombie.gd: head bones not found for '%s', keeping the default head hitbox" % kind)
		_head_bone = -1
		return
	_head_sk = sk
	_head_t = h.t
	(head_hitbox.get_child(0) as CollisionShape3D).shape.radius = h.radius * size_mult
	_update_head_hitbox()


## Moves the head hitbox onto the animated head (every frame, on every peer: whoever shoots
## checks headshots against their own copy, and the server checks the bots' shots).
func _update_head_hitbox() -> void:
	if _head_sk == null: return
	var xf := _head_sk.global_transform
	var base := xf * _head_sk.get_bone_global_pose(_head_bone).origin
	var tip := Vector3.ZERO
	for i in _head_tips: tip += xf * _head_sk.get_bone_global_pose(i).origin
	tip /= _head_tips.size()
	head_hitbox.global_position = base.lerp(tip, _head_t)


## Loads a monster model once and measures its skeleton in the rest pose: how much to scale
## it to `height`, and how to move it so the hips are over the origin and the feet on y = 0.
## Also makes the walk/idle animations loop (they were imported as play-once).
static func _get_monster_info(p_kind: String) -> Dictionary:
	if _monster_info.has(p_kind): return _monster_info[p_kind]
	var m: Dictionary = MONSTERS[p_kind]
	var info := {}
	var scene = load(m.path) if ResourceLoader.exists(m.path) else null
	if scene is PackedScene:
		var inst: Node3D = scene.instantiate()
		var skels := inst.find_children("*", "Skeleton3D", true, false)
		if !skels.is_empty():
			var sk: Skeleton3D = skels[0]
			# Transform from the model's root to the skeleton (the node isn't in the tree yet).
			var xf := Transform3D.IDENTITY
			var n: Node = sk
			while n != inst:
				xf = (n as Node3D).transform * xf
				n = n.get_parent()
			var hips := xf * sk.get_bone_global_rest(0).origin
			var bounds := AABB(hips, Vector3.ZERO)
			for b in sk.get_bone_count():
				bounds = bounds.expand(xf * sk.get_bone_global_rest(b).origin)
			info = {scene = scene, scale = float(m.height) / maxf(bounds.size.y, 0.001),
				offset = Vector3(-hips.x, -bounds.position.y, -hips.z), walk = m.walk}
			for ap in inst.find_children("*", "AnimationPlayer", true, false):
				for a_name in [m.walk, m.idle]:
					if ap.has_animation(a_name): ap.get_animation(a_name).loop_mode = Animation.LOOP_LINEAR
				# Only part of the walk wanted: add a trimmed copy to the model's animation
				# library (the library is shared by every copy of the model, so once is enough).
				if m.has("walk_range") and ap.has_animation(m.walk):
					var trimmed_name: String = m.walk + " (trimmed)"
					var lib: AnimationLibrary = ap.get_animation_library(ap.find_animation_library(ap.get_animation(m.walk)))
					if !lib.has_animation(trimmed_name):
						lib.add_animation(trimmed_name, _trim_animation(ap.get_animation(m.walk), m.walk_range[0], m.walk_range[1]))
					var lib_name: String = ap.find_animation_library(ap.get_animation(m.walk))
					info.walk = trimmed_name if lib_name == "" else lib_name + "/" + trimmed_name
		inst.free()
	if info.is_empty(): push_warning("zombie.gd: couldn't use monster model for '%s' (%s)" % [p_kind, m.path])
	_monster_info[p_kind] = info
	return info


## A looping copy of animation `src` that only covers `from`..`to` seconds. Bone tracks are
## re-sampled 30 times a second; looping blends the last sample back into the first.
static func _trim_animation(src: Animation, from: float, to: float) -> Animation:
	var out := Animation.new()
	out.length = to - from
	out.loop_mode = Animation.LOOP_LINEAR
	var step := 1.0 / 30.0
	for t in src.get_track_count():
		var type := src.track_get_type(t)
		if type != Animation.TYPE_POSITION_3D and type != Animation.TYPE_ROTATION_3D and type != Animation.TYPE_SCALE_3D:
			continue
		var nt := out.add_track(type)
		out.track_set_path(nt, src.track_get_path(t))
		var time := 0.0
		while time < out.length - 0.001:
			var at := from + time
			match type:
				Animation.TYPE_POSITION_3D: out.position_track_insert_key(nt, time, src.position_track_interpolate(t, at))
				Animation.TYPE_ROTATION_3D: out.rotation_track_insert_key(nt, time, src.rotation_track_interpolate(t, at))
				Animation.TYPE_SCALE_3D: out.scale_track_insert_key(nt, time, src.scale_track_interpolate(t, at))
			time += step
	return out


func _limb(parent: Node3D, pivot: Vector3, size: Vector3, offset: Vector3, color: Color) -> Node3D:
	var p := Node3D.new()
	p.position = pivot
	parent.add_child(p)
	_box(p, size, offset, color)
	return p


func _box(parent: Node3D, size: Vector3, pos: Vector3, color: Color, glow := false) -> MeshInstance3D:
	var key := "%s" % size
	if !_box_cache.has(key):
		var bm := BoxMesh.new()
		bm.size = size
		_box_cache[key] = bm
	var mkey := "%s%s" % [color, glow]
	if !_mat_cache.has(mkey):
		var m := StandardMaterial3D.new()
		m.albedo_color = color
		m.roughness = 0.9
		if glow:
			m.emission_enabled = true
			m.emission = color
			m.emission_energy_multiplier = 2.0
		_mat_cache[mkey] = m
	var mi := MeshInstance3D.new()
	mi.mesh = _box_cache[key]
	mi.material_override = _mat_cache[mkey]
	mi.position = pos
	parent.add_child(mi)
	return mi


# --- Every frame -----------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if is_dead: return
	if multiplayer.is_server():
		_server_brain(delta)
	else:
		# Clients: glide toward the server's position (exponential smoothing, frame-rate independent).
		if global_position.distance_to(net_position) > 6.0:
			global_position = net_position   # too far behind (lag spike): just jump there
		else:
			global_position = global_position.lerp(net_position, 1.0 - exp(-12.0 * delta))
		rotation.y = lerp_angle(rotation.y, net_yaw, 1.0 - exp(-10.0 * delta))


func _process(delta: float) -> void:
	if is_dead: return
	# How fast we really moved this frame (works the same on the server and on clients).
	var moved := global_position - _last_pos
	moved.y = 0.0
	_last_pos = global_position
	_move_speed = lerpf(_move_speed, moved.length() / maxf(delta, 0.0001), 1.0 - exp(-15.0 * delta))
	_animate(delta)
	_update_head_hitbox()


## Cheap code animation: legs swing with speed, arms bob forward, attack = arms chop down.
func _animate(delta: float) -> void:
	if kind == "spider":
		_animate_spider(delta)
		return
	if MONSTERS.has(kind):
		if _anim: _animate_monster()
		return
	_anim_t += delta * (2.0 + _move_speed * 1.6)
	var swing := sin(_anim_t) * clampf(_move_speed / 3.0, 0.15, 1.0) * 0.6
	_leg_l.rotation.x = swing
	_leg_r.rotation.x = -swing
	var arm_base := -1.35 if attacking else 0.0   # arms raised high, then chop
	var chop := sin(Time.get_ticks_msec() * 0.02) * 0.9 if attacking else 0.0
	_arm_l.rotation.x = lerpf(_arm_l.rotation.x, arm_base + chop + sin(_anim_t * 0.5) * 0.12, 0.3)
	_arm_r.rotation.x = lerpf(_arm_r.rotation.x, arm_base - chop + cos(_anim_t * 0.5) * 0.12, 0.3)
	_model.position.y = absf(sin(_anim_t)) * 0.04


## Imported monsters: walk (speed matched to how fast it really moves) or idle, and the attack
## animation once each time the "attacking" flag switches on.
func _animate_monster() -> void:
	var m: Dictionary = MONSTERS[kind]
	var now := Time.get_ticks_msec() / 1000.0
	if attacking and !_was_attacking:
		var a_name: String = m.attack.pick_random()
		if _anim.has_animation(a_name):
			var length := _anim.get_animation(a_name).length
			_anim.speed_scale = 1.0
			_anim.play(a_name, BLEND_ATTACK, length / float(m.attack_time))
			_attack_anim_until = now + float(m.attack_time)
	_was_attacking = attacking
	if now < _attack_anim_until: return
	if _move_speed > 0.4:
		if _anim.current_animation != _walk_name: _anim.play(_walk_name, BLEND_MOVE)
		_anim.speed_scale = clampf(_move_speed / float(m.ref_speed), 0.6, 3.2)
	else:
		if _anim.current_animation != m.idle: _anim.play(m.idle, BLEND_MOVE)
		_anim.speed_scale = 1.0


## Spider: leg cycle follows how far it really moved; rears its front up while biting.
func _animate_spider(delta: float) -> void:
	_walk_phase = fmod(_walk_phase + _move_speed * delta / (SPIDER_STRIDE * SPIDER_SIZE) * TAU, TAU * 1000.0)
	_walk_amount = move_toward(_walk_amount, 1.0 if _move_speed > 0.3 else 0.0, delta * 5.0)
	_rear = move_toward(_rear, 1.0 if attacking else 0.0, delta * 6.0)
	_model.rotation.x = 0.45 * _rear   # positive X rotation lifts the front (-Z) up
	_model.position.y = 0.08 * _rear
	if _spider_body:
		# While rearing up the legs keep twitching (a "bite" flurry) even standing still.
		var amount := maxf(_walk_amount, 0.6 * _rear)
		var phase := _walk_phase + (Time.get_ticks_msec() * 0.025 if _rear > 0.1 else 0.0)
		_spider_body.set_instance_shader_parameter("walk_phase", phase)
		_spider_body.set_instance_shader_parameter("walk_amount", amount)


# --- Server brain ----------------------------------------------------------------------------

func _server_brain(delta: float) -> void:
	_think_left -= delta
	if _think_left <= 0.0:
		_think_left = 0.5
		_target = game_mode.nearest_living_player(global_position) if game_mode else null
		_push = game_mode.separation_push(self) if game_mode else Vector3.ZERO
		# Way too far from everyone (got lost, spawned behind something): let the mode move it.
		if _target and _target.global_position.distance_to(global_position) > 110.0 and game_mode:
			game_mode.relocate_zombie(self)
		_update_path()

	# Poison from the Medic's darts ticks down here (server owns zombie health).
	if _poison_left > 0.0:
		var step := minf(delta, _poison_left)
		_poison_left -= step
		_take(_poison_dps * step, _poison_by)
		if is_dead: return

	var want := Vector3.ZERO
	if _target and is_instance_valid(_target) and !_target.is_dead:
		var to := _target.global_position - global_position
		to.y = 0.0
		var d := to.length()
		var dy: float = absf(_target.global_position.y - global_position.y)
		_target_dist = d
		# Where to walk: straight at the target when it's close, on the same floor and nothing is
		# in between; otherwise along the navigation path (around walls, through doors, up stairs).
		var head := to
		var direct := d < DIRECT_CHASE_RANGE and dy < 1.2 and _can_see(_target)
		if !direct:
			var corner := _next_corner()
			if corner != Vector3.INF:
				head = corner - global_position
				head.y = 0.0
				# A path corner well above our feet and close by = the top of a navigation link up
				# a ledge (see multiplayer_test_scene.gd _add_zombie_nav_links): jump up onto it.
				var up := corner.y - global_position.y
				_hop_left -= delta
				if up > 0.6 and up < 3.0 and head.length() < 3.0 and is_on_floor() and _hop_left <= 0.0 and _is_link_top(corner):
					_hop_left = 1.0
					velocity.y = sqrt(2.0 * GRAVITY * (up + 0.5))
		var hd := head.length()
		# Face where we're going (or the target when it's right in front of us).
		var face := to if d < 2.5 else head
		if face.length() > 0.05:
			rotation.y = lerp_angle(rotation.y, atan2(-face.x, -face.z), 1.0 - exp(-8.0 * delta))
		if d > ATTACK_RANGE * 0.7 and hd > 0.001:
			want = head / hd * speed
		_attack_left -= delta
		if d <= ATTACK_RANGE * _scale and dy < 2.0 and _attack_left <= 0.0 and _can_see(_target):
			_attack_left = ATTACK_COOLDOWN
			_attack_anim_left = 0.45
			# The player's health lives on their own peer, so send the damage there.
			var who: int = _target.get_multiplayer_authority()
			if kind == "spider":
				_target.receive_damage.rpc_id(who, damage, ZOMBIE_ATTACKER, "Spider")
				# The bite keeps hurting for a few seconds (the purple poison bubbles show on them).
				_target.receive_poison.rpc_id(who, SPIDER_POISON, SPIDER_POISON_TIME, ZOMBIE_ATTACKER, "Spider")
			else:
				_target.receive_damage.rpc_id(who, damage, ZOMBIE_ATTACKER, "Zombie")
		# Spider: from a few metres away, jump at the target (only from the ground).
		if kind == "spider":
			_leap_left -= delta
			if _leap_left <= 0.0 and d > SPIDER_LEAP_MIN and d < SPIDER_LEAP_MAX and dy < 1.5 and is_on_floor():
				_leap_left = SPIDER_LEAP_COOLDOWN * randf_range(0.8, 1.3)
				var dir := to / maxf(d, 0.001)
				velocity = dir * (d * 1.4 + 0.5) + Vector3.UP * 6.5   # lands just in front of them
				move_and_slide()
				net_position = global_position
				net_yaw = rotation.y
				return
	want += _push * speed * 0.7
	# Monsters plant their feet for the swing instead of sliding forward while attacking.
	if MONSTERS.has(kind) and _attack_anim_left > 0.0:
		want = Vector3.ZERO

	_attack_anim_left -= delta
	attacking = _attack_anim_left > 0.0
	# Smoothly turn the wanted direction into velocity (zombies can't stop on a dime).
	# In the air (a spider mid-leap) keep the jump's speed instead of steering.
	var k := 1.0 - exp(-6.0 * delta) if is_on_floor() else 1.0 - exp(-0.5 * delta)
	velocity.x = lerpf(velocity.x, want.x, k)
	velocity.z = lerpf(velocity.z, want.z, k)
	if is_on_floor():
		velocity.y = maxf(velocity.y, -1.0)
	else:
		velocity.y -= GRAVITY * delta
	# Stuck against something (a crate, a step) while trying to walk: hop.
	var horiz := Vector2(velocity.x, velocity.z).length()
	if want.length() > 1.0 and horiz < 0.4 and is_on_floor():
		_stuck_for += delta
		if _stuck_for > 0.8:
			velocity.y = 6.5
			_stuck_for = 0.0
	else:
		_stuck_for = 0.0
	# Not getting anywhere for a while although we want to (sliding along a wall at the foot of a
	# step, say - then the speed isn't 0, so the check above never fires): hop towards where we
	# want to go.
	_progress_left -= delta
	if _progress_left <= 0.0:
		_progress_left = 1.5
		var moved := Vector2(global_position.x - _progress_from.x, global_position.z - _progress_from.z).length()
		if want.length() > 1.0 and moved < 0.8 and is_on_floor() and _target_dist > 3.0:
			velocity = Vector3(want.x, 0.0, want.z).normalized() * speed + Vector3.UP * 6.5
		_progress_from = global_position
	# Stairs: lift onto the step in front of us instead of walking into it like a wall.
	if !_try_step_up(want, delta):
		move_and_slide()
	if global_position.y < -20.0 and game_mode:
		game_mode.zombie_killed(self, 0)   # fell off the map: no reward
	net_position = global_position
	net_yaw = rotation.y


# --- Pathfinding and stairs (server only) ---------------------------------------------------

## Asks the navigation mesh (baked by the level when the server starts, see
## multiplayer_test_scene.gd _setup_navigation) for a path to the target. Called twice a second.
func _update_path() -> void:
	_path = PackedVector3Array()
	_path_i = 0
	if _target == null or !is_instance_valid(_target): return
	var map := _nav_map()
	if NavigationServer3D.map_get_iteration_id(map) == 0: return   # no mesh yet (or no level)
	_path = NavigationServer3D.map_get_path(map, global_position, _target.global_position, true)
	_path_i = 1   # point 0 is where we stand


## The zombies' own navigation map (thinner agents, see multiplayer_test_scene.gd
## _setup_zombie_navigation), or the normal one if the level didn't make it.
func _nav_map() -> RID:
	var lvl = game_mode.level if game_mode else null
	if lvl and lvl.has_meta("zombie_nav_map"): return lvl.get_meta("zombie_nav_map")
	return get_world_3d().navigation_map


## Is this path corner the upper end of a navigation link up a ledge? (The level lists them.)
func _is_link_top(p: Vector3) -> bool:
	var lvl = game_mode.level if game_mode else null
	if lvl == null or !lvl.has_meta("zombie_link_tops"): return false
	for t: Vector3 in lvl.get_meta("zombie_link_tops"):
		if t.distance_squared_to(p) < 0.25: return true
	return false


## The next corner of the path to walk to (INF = no usable path, just go straight).
func _next_corner() -> Vector3:
	while _path_i < _path.size():
		var p: Vector3 = _path[_path_i]
		var off := p - global_position
		# Reached this corner (measured on the ground only, so stairs don't matter): next one.
		if Vector2(off.x, off.z).length() < 0.6 and absf(off.y) < 1.6:
			_path_i += 1
			continue
		return p
	return Vector3.INF


## Is there a clear line (no wall or floor) from our chest to the target's chest?
func _can_see(t: Node3D) -> bool:
	var q := PhysicsRayQueryParameters3D.create(global_position + Vector3.UP * 1.2 * _scale, t.global_position + Vector3.UP * 1.2, 0b01)
	return get_world_3d().direct_space_state.intersect_ray(q).is_empty()


## Walking UP stairs (same idea as the player's _snap_up_stairs_check): pretend we already took a
## small step forward from just above step height, sweep the body down onto whatever is there, and if
## that is a walkable step at most STEP_HEIGHT above our feet, move onto it.
## Uses the direction we WANT to go, not the velocity: bumping into the step's front face makes
## move_and_slide cancel the forward speed, so the velocity alone would never get us onto it.
func _try_step_up(want: Vector3, delta: float) -> bool:
	var was := _stepped_last
	_stepped_last = false
	if !is_on_floor() and !was: return false
	if velocity.y > 0.0: return false
	var flat := Vector3(want.x, 0.0, want.z)
	if flat.length() < 0.5: return false
	var dir := flat.normalized()
	var move := dir * maxf(flat.length() * delta, 0.12)
	# Only bother when something is actually in the way at foot level.
	var ahead := PhysicsTestMotionParameters3D.new()
	ahead.from = global_transform
	ahead.motion = move
	if !PhysicsServer3D.body_test_motion(get_rid(), ahead): return false
	# Start the sweep just above the tallest step (not higher: under a low, sloped stair ceiling a
	# start point higher up would already be inside the ceiling and the step would never work).
	var lift := STEP_HEIGHT + 0.08
	var from := global_transform.translated(move + Vector3(0, lift, 0))
	var down := PhysicsTestMotionParameters3D.new()
	down.from = from
	down.motion = Vector3(0, -lift, 0)
	var res := PhysicsTestMotionResult3D.new()
	if !PhysicsServer3D.body_test_motion(get_rid(), down, res): return false
	if !(res.get_collider() is StaticBody3D): return false
	var landing := from.origin + res.get_travel()
	var h := landing.y - global_position.y
	if h <= 0.02 or h > STEP_HEIGHT: return false
	var hit := res.get_collision_point()
	if hit.y - global_position.y > STEP_HEIGHT: return false
	# The sweep may touch the step's edge (rounded capsule bottom), so check the top surface
	# just past that point with a short ray: it must be flat enough to stand on.
	var top := hit + dir * 0.1
	var q := PhysicsRayQueryParameters3D.create(top + Vector3.UP * 0.3, top + Vector3.DOWN * 0.3, 0b01)
	var ray := get_world_3d().direct_space_state.intersect_ray(q)
	if ray.is_empty() or (ray.normal as Vector3).y < 0.75: return false
	global_position = landing
	velocity = Vector3(want.x, 0.0, want.z)   # keep walking at full speed up the stairs
	apply_floor_snap()
	_stepped_last = true
	return true


## Server: lowers health and tells the mode when we die.
func _take(amount: float, attacker_id: int) -> void:
	if is_dead or !multiplayer.is_server(): return
	health -= int(ceil(amount))
	if health <= 0 and game_mode:
		game_mode.zombie_killed(self, attacker_id)


# --- Messages from weapons (same names/arguments as on the player) -----------------------------

## Shooter -> server. call_local: the host shooting runs it straight away on itself.
@rpc("any_peer", "call_local", "reliable")
func receive_damage(amount: int = 1, attacker_id: int = 0, _weapon := "") -> void:
	if !multiplayer.is_server() or is_dead: return
	if attacker_id == 0:
		attacker_id = multiplayer.get_remote_sender_id()
		if attacker_id == 0: attacker_id = 1
	_take(amount, attacker_id)


## Dynamite pushes zombies around a bit (less than players - they're heavy and dumb).
@rpc("any_peer", "call_local", "reliable")
func receive_knockback(impulse: Vector3) -> void:
	if !multiplayer.is_server() or is_dead: return
	velocity += impulse * 0.6


## Medic's dart: damage over time.
@rpc("any_peer", "call_local", "reliable")
func receive_poison(total: float, seconds: float, attacker_id: int, _weapon := "") -> void:
	if !multiplayer.is_server() or is_dead: return
	_poison_left = maxf(seconds, 0.1)
	_poison_dps = total / _poison_left
	_poison_by = attacker_id


## The syringe looks for this method to decide "is this something a dart can hit?".
## Zombies are never teammates, so they only ever get poisoned - healing does nothing.
@rpc("any_peer", "call_local", "reliable")
func receive_heal_over_time(_total: float, _seconds: float, _cap: int) -> void:
	pass


## Everyone: play the death (called by wave_survival.gd when the server says we died).
func die_visual() -> void:
	if is_dead and _shape.disabled: return
	is_dead = true
	attacking = false
	_shape.set_deferred("disabled", true)
	if _hit_body: _hit_body.set_deferred("collision_layer", 0)
	head_hitbox.set_deferred("monitorable", false)
	head_hitbox.get_child(0).set_deferred("disabled", true)
	var tw := create_tween()
	if MONSTERS.has(kind) and _anim:
		# Play the model's own death animation, lie there a moment, sink into the ground.
		set_process(false)
		var m: Dictionary = MONSTERS[kind]
		_anim.speed_scale = 1.0
		_anim.play(m.death, 0.1, float(m.death_speed))
		var dur := _anim.get_animation(m.death).length / float(m.death_speed) if _anim.has_animation(m.death) else 0.8
		tw.tween_interval(dur + 1.0)
		tw.tween_property(_model, "position:y", -1.5, 1.2)
		tw.tween_callback(queue_free)
		return
	if MONSTERS.has(kind):
		# Dedicated server (no model): just remove it after the same time clients take.
		tw.tween_interval(3.0)
		tw.tween_callback(queue_free)
		return
	if kind == "spider":
		# Flip onto its back with the legs still (the classic dead spider), then sink away.
		if _spider_body: _spider_body.set_instance_shader_parameter("walk_amount", 0.0)
		set_process(false)
		tw.tween_property(_model, "rotation:z", PI, 0.35).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		tw.parallel().tween_property(_model, "position:y", 0.45, 0.35)
		tw.tween_interval(1.2)
		tw.tween_property(_model, "position:y", -0.6, 1.0)
		tw.tween_callback(queue_free)
		return
	# Topple backwards, lie there a moment, sink into the ground, gone.
	tw.tween_property(_model, "rotation:x", PI * 0.5, 0.45).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.parallel().tween_property(_model, "position:y", 0.15, 0.45)
	tw.tween_interval(1.2)
	tw.tween_property(_model, "position:y", -1.2, 1.2)
	tw.tween_callback(queue_free)

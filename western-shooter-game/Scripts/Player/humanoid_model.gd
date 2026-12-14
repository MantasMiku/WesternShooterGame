extends Node3D
## Prototype third-person body for the player classes, built from boxes and cylinders in code
## (no model files needed). Replaces the old capsule. Other players see it; you see only
## its shadow (your own body is hidden from your own camera, like the capsule was).
##
## What it does:
##  - Builds a blocky humanoid with a different outfit per class, so each class reads by its
##    silhouette:
##      Sheriff    - big build, long duster coat, tall wide hat, gold star, moustache
##      Medic      - slim, white doctor's coat with a red cross on the back, bowler hat,
##                   spectacles, medical satchel
##      Gunslinger - lean, poncho, flat-brim hat, bandana over the face, two holsters, spurs
##      Bomber     - stocky miner, hard hat with a lamp, beard, overalls, dynamite bandolier
##  - Team colour goes on the big shirt/poncho areas, the hat band and the scarf/armband.
##  - Animates itself from the player's movement and aim, on every peer:
##    walk / sprint / strafe / backpedal, crouch and crouch-walk, jump and landing dip,
##    idle look-around, head and gun follow the look direction (camera pitch), arms reach the
##    gun with 2-bone IK, recoil, reload, melee and throw swings, weapon switch, hit flinch,
##    death fall, Medic-call wave, and gestures (wave, tip_hat, point, cheer, twirl).
##  - G plays your class's taunt for everyone (Sheriff tips his hat, Medic waves,
##    Gunslinger twirls his revolvers, Bomber cheers).
##  - Try everything in Scenes/Debug/animation_viewer.tscn (press F6 there).
##  - Holds a copy of the real weapon model (taken from the first-person viewmodel).
##
## Lives at PlayerController/WorldModel/Humanoid (player_controller.tscn). Purely visual -
## hit detection still uses the player's capsule and head hitbox, which this body fits inside.
## The class is picked automatically from the player's scene file (medic.tscn -> Medic) unless
## `outfit` is set in the Inspector.

@export_enum("Auto", "Sheriff", "Medic", "Gunslinger", "Bomber", "Plain") var outfit := 0

const OUTFIT_NAMES := ["auto", "sheriff", "medic", "gunslinger", "bomber", "plain"]

# --- Body measurements (metres). This node sits at the feet; the body faces -Z. -------------
## Hip joint height. Leg length THIGH + SHIN + ankle (0.05) = HIP_Y - 0.02.
const HIP_Y := 0.95
const THIGH := 0.45
const SHIN := 0.43
const UPPER_ARM := 0.29
const FOREARM := 0.27
const HAND_REACH := 0.04        # wrist to the middle of the hand
const TORSO_H := 0.45           # torso box height; the head centre ends up at ~1.63 m
const SPINE_Y := 0.07           # spine joint above the hips

## Mark put on outline hulls by Scripts/Effects/outline.gd (copied prop meshes bring theirs along).
const HULL_META := &"_outline_hull"

var player: CharacterBody3D

# Rig
var _hips: Node3D
var _spine: Node3D
var _neck: Node3D
var _hat: Node3D                 # every hat part hangs off this (tip-hat gesture)
var _aim: Node3D                 # chest point that pitches with the camera; props hang off it
var _root_r: Node3D              # right-hand prop (hand sits at its origin)
var _root_l: Node3D              # left-hand prop (dual revolvers only)
var _leg_hip: Array[Node3D] = [] # [left, right]
var _leg_knee: Array[Node3D] = []
var _arm_shoulder: Array[Node3D] = []
var _arm_elbow: Array[Node3D] = []

# Look
var _p := {}                     # this outfit's numbers (see _outfit_params)
var _mats := {}                  # colour -> shared material
var _team_mat: StandardMaterial3D
var _team_dark: StandardMaterial3D
var _layers := 1                 # render layers for everything we create (own body: hidden layer)

# Animation state
var _last_pos := Vector3.ZERO
var _vel := Vector3.ZERO
var _phase := 0.0
var _air := 0.0
var _t := 0.0
var _hand_r := Vector3.ZERO      # current hand targets (spine space), smoothed
var _hand_l := Vector3.ZERO
var _kick := 0.0                 # 1 right after a shot, fades out
var _swing := 0.0                # melee / throw swing, 1 -> 0
var _reload := 0.0               # held up while reloading (refreshed per round)
var _switch := 0.0               # weapon switch: 1 = new weapon just came out, rising into place
var _sprint := 0.0               # 0..1 blends (smoothed so poses never snap)
var _crouch := 0.0
var _idle := 0.0
var _call := 0.0                 # Medic call wave
var _land := 0.0                 # landing dip, 1 -> 0
var _air_time := 0.0
var _flinch := 0.0               # hit reaction, 1 -> 0
var _flinch_side := 1.0
var _since_action := 0.0         # seconds since the last shot / reload (for idling)
var _last_health := 0
var _visible_for := 0.0          # seconds the body has been visible (alive)
var _gesture := ""               # gesture playing now ("" = none)
var _g_t := 0.0
var _dead := 0.0                 # > 0 while the death animation plays (seconds)
var _death_dir := 0              # 0 backwards, 1 right, 2 left
var _death_xf := Transform3D()
var _rest_xf := Transform3D()    # our transform under WorldModel (restored on respawn)
var _outfit_key := "plain"
var _head_node: Node3D           # the player's Head (moves down when crouching)

## Animation viewer overrides: "velocity" (local m/s, -Z = forward), "air" (bool), "crouch" (0..1).
## Empty in the game.
var debug := {}

# Weapon
var _weapon: Node
var _kind := "none"              # long, dual, pistol, melee, thrown, none
var _grip_r := Vector3.ZERO      # where the right hand holds (aim space)
var _grip_l := Vector3.ZERO      # dual: left gun position (aim space)
var _l_off := Vector3.ZERO       # long guns: left hand position in the gun's own space
var _two_hands := false
var _flashes: Array[GPUParticles3D] = []


func _ready() -> void:
	player = _find_player()
	# A dedicated server draws nothing, so don't build anything there.
	if DisplayServer.get_name() == "headless":
		set_process(false)
		return
	_team_mat = StandardMaterial3D.new()
	_team_mat.roughness = 0.85
	_team_dark = StandardMaterial3D.new()
	_team_dark.roughness = 0.85
	set_team_color(Color(0.6, 0.6, 0.6))
	var key: String = OUTFIT_NAMES[outfit]
	if key == "auto": key = _auto_outfit()
	_outfit_key = key
	_rest_xf = transform
	_p = _outfit_params(key)
	_build_body()
	match key:
		"sheriff": _dress_sheriff()
		"medic": _dress_medic()
		"gunslinger": _dress_gunslinger()
		"bomber": _dress_bomber()
		_: _dress_plain()
	# Weapons: WeaponManager emits weapon_changed before everything is ready, so the prop is
	# built a frame later (call_deferred), once the outline and render layers are set up.
	if player:
		_last_pos = player.global_position
		_head_node = player.get_node_or_null("HeadOriginalPosition/Head")
		var hp = player.get("health")
		if hp != null: _last_health = hp
		var wm = player.get_node_or_null("WeaponManager")
		if wm:
			wm.weapon_changed.connect(_on_weapon_changed)
			if wm.has_signal("visual_played"):
				wm.visual_played.connect(_on_visual)
	_hand_r = _arm_shoulder[1].position + Vector3(0.05, -0.55, 0)
	_hand_l = _arm_shoulder[0].position + Vector3(-0.05, -0.55, 0)
	# G = taunt (created here if the project doesn't define it; rebind in Project Settings).
	if !InputMap.has_action("taunt"):
		InputMap.add_action("taunt")
		var ev := InputEventKey.new()
		ev.physical_keycode = KEY_G
		InputMap.action_add_event("taunt", ev)


## Called by the player with its team colour (also used for free-for-all colours).
func set_team_color(c: Color) -> void:
	if _team_mat == null: return
	_team_mat.albedo_color = c
	_team_dark.albedo_color = c.darkened(0.45)


func _find_player() -> CharacterBody3D:
	var n := get_parent()
	while n and !(n is CharacterBody3D): n = n.get_parent()
	return n as CharacterBody3D


## "res://Scenes/Medic/medic.tscn" -> "medic".
func _auto_outfit() -> String:
	if player == null: return "plain"
	var file := str(player.scene_file_path).get_file().get_basename().to_lower()
	return file if file in ["sheriff", "medic", "gunslinger", "bomber"] else "plain"


# =============================================================================================
#  Outfits
# =============================================================================================

## Body proportions and base colours per class.
func _outfit_params(key: String) -> Dictionary:
	var p := {
		"torso_w": 0.42, "torso_d": 0.26, "shoulder_x": 0.26, "hip_x": 0.11, "limb": 0.12,
		"skin": Color(0.86, 0.66, 0.5), "pants": Color(0.3, 0.26, 0.22), "boots": Color(0.2, 0.13, 0.08),
		"torso": "team", "upper": "team", "lower": "team", "hand": "skin",
	}
	match key:
		"sheriff":
			p.merge({"torso_w": 0.5, "torso_d": 0.3, "shoulder_x": 0.3, "hip_x": 0.12, "limb": 0.135,
				"pants": Color(0.27, 0.23, 0.2), "boots": Color(0.22, 0.13, 0.08),
				"upper": Color(0.5, 0.37, 0.23), "lower": Color(0.5, 0.37, 0.23)}, true)
		"medic":
			p.merge({"torso_w": 0.4, "torso_d": 0.24, "shoulder_x": 0.245, "hip_x": 0.1, "limb": 0.11,
				"skin": Color(0.9, 0.73, 0.6), "pants": Color(0.2, 0.2, 0.22), "boots": Color(0.12, 0.1, 0.09),
				"upper": Color(0.9, 0.88, 0.82), "lower": Color(0.9, 0.88, 0.82), "hand": Color(0.95, 0.95, 0.93)}, true)
		"gunslinger":
			p.merge({"torso_w": 0.4, "torso_d": 0.23, "shoulder_x": 0.245, "hip_x": 0.1, "limb": 0.11,
				"skin": Color(0.74, 0.53, 0.38), "pants": Color(0.4, 0.33, 0.25), "boots": Color(0.24, 0.14, 0.07),
				"torso": Color(0.82, 0.76, 0.63), "upper": Color(0.82, 0.76, 0.63), "lower": Color(0.82, 0.76, 0.63),
				"hand": Color(0.36, 0.22, 0.12)}, true)
		"bomber":
			p.merge({"torso_w": 0.52, "torso_d": 0.33, "shoulder_x": 0.31, "hip_x": 0.13, "limb": 0.145,
				"skin": Color(0.82, 0.6, 0.46), "pants": Color(0.42, 0.33, 0.21), "boots": Color(0.2, 0.15, 0.1),
				"upper": "team", "lower": "skin", "hand": Color(0.45, 0.32, 0.18)}, true)
	return p


func _dress_plain() -> void:
	_add_eyes()


## Big lawman: duster coat, leather vest, gold star, tall wide hat, moustache.
func _dress_sheriff() -> void:
	var w: float = _p.torso_w
	var d: float = _p.torso_d
	var coat := Color(0.5, 0.37, 0.23)
	var leather := Color(0.3, 0.19, 0.11)
	var gold := Color(0.95, 0.76, 0.25)
	# Vest panels over the team-coloured shirt (the shirt shows in the middle).
	for s in [-1, 1]:
		_box(_spine, Vector3(0.15, TORSO_H * 0.86, 0.02), Vector3(s * (w * 0.5 - 0.075), TORSO_H * 0.47, -d * 0.5 - 0.01), leather)
	# Duster: back and sides of the chest, plus long tails from the hips.
	_box(_spine, Vector3(w + 0.04, TORSO_H + 0.02, 0.03), Vector3(0, TORSO_H * 0.5, d * 0.5 + 0.015), coat)
	for s in [-1, 1]:
		_box(_spine, Vector3(0.03, TORSO_H, d + 0.02), Vector3(s * (w * 0.5 + 0.015), TORSO_H * 0.5, 0.005), coat)
		_box(_hips, Vector3(0.03, 0.5, d * 0.8), Vector3(s * (w * 0.5 + 0.03), -0.24, 0.04), coat)
	_box(_hips, Vector3(w + 0.08, 0.58, 0.03), Vector3(0, -0.26, d * 0.5 + 0.03), coat)
	# Collar
	_box(_spine, Vector3(w * 0.75, 0.07, d + 0.06), Vector3(0, TORSO_H - 0.02, 0.01), coat)
	# Star badge (two squares turned 45 degrees from each other).
	var star := Vector3(-w * 0.27, TORSO_H * 0.68, -d * 0.5 - 0.025)
	_box(_spine, Vector3(0.06, 0.06, 0.012), star, gold, Vector3(0, 0, 0))
	_box(_spine, Vector3(0.06, 0.06, 0.012), star, gold, Vector3(0, 0, PI / 4))
	# Gun belt and buckle.
	_box(_hips, Vector3(w + 0.03, 0.06, d + 0.03), Vector3(0, 0.06, 0), leather)
	_box(_hips, Vector3(0.08, 0.055, 0.015), Vector3(0, 0.06, -d * 0.5 - 0.02), gold)
	# Ten-gallon hat: wide brim, tall crown, team band.
	var hat := Color(0.38, 0.26, 0.15)
	_cyl(_hat, 0.3, 0.3, 0.025, Vector3(0, 0.0, 0), hat)
	_cyl(_hat, 0.12, 0.145, 0.17, Vector3(0, 0.095, 0), hat)
	_cyl(_hat, 0.148, 0.148, 0.04, Vector3(0, 0.03, 0), _team_mat)
	# Face: eyes in the hat's shadow, big moustache.
	_add_eyes()
	_box(_neck, Vector3(0.16, 0.035, 0.03), Vector3(0, 0.085, -0.13), Color(0.22, 0.14, 0.08))


## Frontier doctor: long white coat (red cross on the back), team waistcoat, bowler hat,
## round spectacles, satchel with a cross on the hip, team armband.
func _dress_medic() -> void:
	var w: float = _p.torso_w
	var d: float = _p.torso_d
	var coat := Color(0.9, 0.88, 0.82)
	var red := Color(0.8, 0.12, 0.1)
	var brown := Color(0.35, 0.22, 0.12)
	# Open coat: back, sides, lapels; the waistcoat (team colour) shows down the front.
	_box(_spine, Vector3(w + 0.04, TORSO_H + 0.02, 0.03), Vector3(0, TORSO_H * 0.5, d * 0.5 + 0.015), coat)
	for s in [-1, 1]:
		_box(_spine, Vector3(0.03, TORSO_H, d + 0.02), Vector3(s * (w * 0.5 + 0.015), TORSO_H * 0.5, 0.005), coat)
		_box(_spine, Vector3(0.09, TORSO_H, 0.02), Vector3(s * (w * 0.5 - 0.04), TORSO_H * 0.5, -d * 0.5 - 0.01), coat)
		_box(_hips, Vector3(0.03, 0.46, d * 0.75), Vector3(s * (w * 0.5 + 0.03), -0.22, 0.03), coat)
	_box(_hips, Vector3(w + 0.07, 0.52, 0.03), Vector3(0, -0.23, d * 0.5 + 0.03), coat)
	# Red cross on the back, visible from behind.
	_box(_spine, Vector3(0.16, 0.05, 0.01), Vector3(0, TORSO_H * 0.6, d * 0.5 + 0.035), red)
	_box(_spine, Vector3(0.05, 0.16, 0.01), Vector3(0, TORSO_H * 0.6, d * 0.5 + 0.035), red)
	# Satchel on the right hip, strap across the chest.
	_box(_hips, Vector3(0.09, 0.17, 0.22), Vector3(w * 0.5 + 0.07, -0.06, 0.0), brown)
	_box(_hips, Vector3(0.012, 0.09, 0.09), Vector3(w * 0.5 + 0.12, -0.05, 0.0), Color(0.95, 0.95, 0.92))
	_box(_hips, Vector3(0.014, 0.07, 0.022), Vector3(w * 0.5 + 0.125, -0.05, 0.0), red)
	_box(_hips, Vector3(0.014, 0.022, 0.07), Vector3(w * 0.5 + 0.125, -0.05, 0.0), red)
	_box(_spine, Vector3(0.04, 0.6, 0.015), Vector3(0, TORSO_H * 0.48, -d * 0.5 - 0.025), brown, Vector3(0, 0, 0.72))
	# Team armband on the left arm.
	var lim: float = _p.limb
	_box(_arm_shoulder[0], Vector3(lim + 0.025, 0.07, lim + 0.025), Vector3(0, -0.13, 0), _team_mat)
	# Bowler hat with team band.
	var hat := Color(0.14, 0.12, 0.11)
	_cyl(_hat, 0.185, 0.185, 0.02, Vector3(0, 0.0, 0), hat)
	_cyl(_hat, 0.1, 0.13, 0.13, Vector3(0, 0.07, 0), hat)
	_cyl(_hat, 0.133, 0.133, 0.03, Vector3(0, 0.02, 0), _team_mat)
	# Eyes behind round spectacles.
	_add_eyes()
	var glass := _mat(Color(0.7, 0.85, 0.9), 0.0, 0.3)
	for s in [-1, 1]:
		_cyl(_neck, 0.038, 0.038, 0.012, Vector3(s * 0.055, 0.17, -0.134), glass, Vector3(PI / 2, 0, 0))
	_box(_neck, Vector3(0.04, 0.01, 0.01), Vector3(0, 0.175, -0.135), hat)
	# Neat little moustache.
	_box(_neck, Vector3(0.09, 0.02, 0.02), Vector3(0, 0.09, -0.13), Color(0.3, 0.2, 0.12))


## Lean drifter: team poncho with stripes, flat-brim hat, bandana over the mouth,
## two holsters, spurs.
func _dress_gunslinger() -> void:
	var w: float = _p.torso_w
	var d: float = _p.torso_d
	var cream := Color(0.86, 0.8, 0.66)
	var leather := Color(0.32, 0.19, 0.1)
	var gold := Color(0.85, 0.7, 0.3)
	# Poncho over the shoulders and chest (the big team-colour area), with two stripes.
	_box(_spine, Vector3(w + 0.12, TORSO_H * 0.72, d + 0.12), Vector3(0, TORSO_H * 0.64, 0), _team_mat)
	for y in [0.42, 0.56]:
		_box(_spine, Vector3(w + 0.13, 0.03, d + 0.13), Vector3(0, TORSO_H * y, 0), cream)
	_box(_spine, Vector3(w + 0.13, 0.025, d + 0.13), Vector3(0, TORSO_H * 0.3, 0), _team_dark)
	# Gun belt (tilted) and a holster on each hip.
	_box(_hips, Vector3(w + 0.04, 0.05, d + 0.04), Vector3(0, 0.05, 0), leather, Vector3(0, 0, 0.12))
	for s in [-1, 1]:
		_box(_hips, Vector3(0.06, 0.18, 0.11), Vector3(s * (w * 0.5 + 0.04), -0.1, 0.0), leather)
	# Spurs on the boot heels.
	for k in _leg_knee:
		_box(k, Vector3(0.03, 0.03, 0.05), Vector3(0, -SHIN + 0.0, 0.11), gold)
	# Flat-brim gambler hat.
	var hat := Color(0.13, 0.11, 0.1)
	_cyl(_hat, 0.26, 0.26, 0.02, Vector3(0, 0.0, 0), hat)
	_cyl(_hat, 0.125, 0.125, 0.09, Vector3(0, 0.05, 0), hat)
	_cyl(_hat, 0.128, 0.128, 0.025, Vector3(0, 0.02, 0), _team_mat)
	# Eyes above a bandana that covers the lower face, knot at the back.
	_add_eyes()
	_box(_neck, Vector3(0.255, 0.1, 0.02), Vector3(0, 0.07, -0.128), _team_dark)
	_box(_neck, Vector3(0.14, 0.06, 0.02), Vector3(0, 0.0, -0.13), _team_dark, Vector3(0, 0, PI / 4))
	_box(_neck, Vector3(0.05, 0.05, 0.03), Vector3(0, 0.08, 0.135), _team_dark)


## Stocky miner: hard hat with a lamp, goggles, beard, overalls, dynamite bandolier.
func _dress_bomber() -> void:
	var w: float = _p.torso_w
	var d: float = _p.torso_d
	var canvas: Color = _p.pants
	var leather := Color(0.3, 0.19, 0.1)
	var red := Color(0.78, 0.16, 0.1)
	# Overalls bib and straps over the team shirt.
	_box(_spine, Vector3(w * 0.62, TORSO_H * 0.5, 0.02), Vector3(0, TORSO_H * 0.25, -d * 0.5 - 0.01), canvas)
	for s in [-1, 1]:
		_box(_spine, Vector3(0.05, TORSO_H * 0.55, 0.02), Vector3(s * 0.13, TORSO_H * 0.74, -d * 0.5 - 0.01), canvas)
		_box(_spine, Vector3(0.05, TORSO_H, 0.02), Vector3(s * 0.13, TORSO_H * 0.5, d * 0.5 + 0.01), canvas)
	_box(_spine, Vector3(w + 0.01, 0.1, d + 0.01), Vector3(0, 0.05, 0), canvas)
	# Bandolier from the right hip to the left shoulder, with dynamite sticks.
	var c := Vector3(0, TORSO_H * 0.5, -d * 0.5 - 0.03)
	var ang := 0.72
	_box(_spine, Vector3(0.06, 0.66, 0.025), c, leather, Vector3(0, 0, ang))
	var along := Vector3(-sin(ang), cos(ang), 0)
	for t in [-0.21, -0.07, 0.07, 0.21]:
		_cyl(_spine, 0.026, 0.026, 0.12, c + along * t + Vector3(0, 0, -0.03), red, Vector3(0, 0, ang + PI / 2))
	# Belt with pouches.
	_box(_hips, Vector3(w + 0.03, 0.06, d + 0.03), Vector3(0, 0.06, 0), leather)
	for s in [-1, 1]:
		_box(_hips, Vector3(0.1, 0.1, 0.06), Vector3(s * 0.15, 0.0, -d * 0.5 - 0.03), leather)
	# Miner's hard hat with a lamp, goggles on the forehead.
	var helmet := Color(0.8, 0.63, 0.22)
	_cyl(_hat, 0.17, 0.17, 0.02, Vector3(0, 0.0, 0), helmet)
	_cyl(_hat, 0.1, 0.15, 0.14, Vector3(0, 0.07, 0), helmet)
	_cyl(_hat, 0.152, 0.152, 0.025, Vector3(0, 0.015, 0), _team_mat)
	_cyl(_hat, 0.04, 0.04, 0.05, Vector3(0, 0.06, -0.15), Color(0.2, 0.2, 0.2), Vector3(PI / 2, 0, 0))
	_cyl(_hat, 0.03, 0.03, 0.01, Vector3(0, 0.06, -0.178), _mat(Color(1, 0.9, 0.5), 0.0, 2.0), Vector3(PI / 2, 0, 0))
	_add_eyes()
	for s in [-1, 1]:
		_cyl(_neck, 0.035, 0.035, 0.025, Vector3(s * 0.06, 0.235, -0.13), Color(0.25, 0.18, 0.1), Vector3(PI / 2, 0, 0))
	# Big beard.
	_box(_neck, Vector3(0.24, 0.13, 0.07), Vector3(0, 0.05, -0.105), Color(0.38, 0.22, 0.11))


func _add_eyes() -> void:
	for s in [-1, 1]:
		_box(_neck, Vector3(0.04, 0.03, 0.01), Vector3(s * 0.055, 0.17, -0.128), Color(0.08, 0.06, 0.05))


# =============================================================================================
#  Skeleton
# =============================================================================================

## Hips -> legs and spine -> neck/head, shoulders/arms and the aim point. Every joint is an
## empty Node3D; boxes hang off the joints so rotating a joint moves everything below it.
func _build_body() -> void:
	var w: float = _p.torso_w
	var d: float = _p.torso_d
	var lim: float = _p.limb
	_hips = _joint(self, Vector3(0, HIP_Y, 0), "Hips")
	_box(_hips, Vector3(w * 0.92, 0.2, d * 0.92), Vector3(0, 0.02, 0), _p.pants)
	for s in [-1, 1]:
		var hip := _joint(_hips, Vector3(s * float(_p.hip_x), -0.02, 0), "HipL" if s < 0 else "HipR")
		_box(hip, Vector3(lim + 0.02, THIGH, lim + 0.02), Vector3(0, -THIGH * 0.5, 0), _p.pants)
		var knee := _joint(hip, Vector3(0, -THIGH, 0), "Knee")
		_box(knee, Vector3(lim + 0.005, SHIN, lim + 0.005), Vector3(0, -SHIN * 0.5, 0), _p.pants)
		_box(knee, Vector3(lim + 0.04, 0.17, lim + 0.04), Vector3(0, -SHIN + 0.08, 0), _p.boots)   # boot shaft
		_box(knee, Vector3(lim + 0.035, 0.1, 0.26), Vector3(0, -SHIN, -0.05), _p.boots)            # foot
		_leg_hip.append(hip)
		_leg_knee.append(knee)
	_spine = _joint(_hips, Vector3(0, SPINE_Y, 0), "Spine")
	_box(_spine, Vector3(w, TORSO_H, d), Vector3(0, TORSO_H * 0.5, 0), _pick(_p.torso))
	_neck = _joint(_spine, Vector3(0, TORSO_H, 0), "Neck")
	_box(_neck, Vector3(0.1, 0.07, 0.1), Vector3(0, 0.025, 0), _p.skin)
	_box(_neck, Vector3(0.24, 0.26, 0.25), Vector3(0, 0.15, 0), _p.skin)
	for s in [-1, 1]:
		var sh := _joint(_spine, Vector3(s * float(_p.shoulder_x), TORSO_H - 0.065, 0), "ShoulderL" if s < 0 else "ShoulderR")
		_box(sh, Vector3(lim, UPPER_ARM + 0.04, lim), Vector3(0, -UPPER_ARM * 0.5 + 0.02, 0), _pick(_p.upper))
		var el := _joint(sh, Vector3(0, -UPPER_ARM, 0), "Elbow")
		_box(el, Vector3(lim - 0.012, FOREARM, lim - 0.012), Vector3(0, -FOREARM * 0.5, 0), _pick(_p.lower))
		_box(el, Vector3(0.085, 0.1, 0.09), Vector3(0, -FOREARM - HAND_REACH + 0.01, 0), _pick(_p.hand))
		_arm_shoulder.append(sh)
		_arm_elbow.append(el)
	_hat = _joint(_neck, Vector3(0, 0.27, 0), "Hat")   # hats hang off this, so they can be tipped
	_aim = _joint(_spine, Vector3(0, TORSO_H - 0.1, 0), "Aim")
	_root_r = _joint(_aim, Vector3.ZERO, "PropR")
	_root_l = _joint(_aim, Vector3.ZERO, "PropL")


func _joint(parent: Node3D, pos: Vector3, n: String) -> Node3D:
	var j := Node3D.new()
	j.name = n
	j.position = pos
	parent.add_child(j)
	return j


## Colour, "team", "team_dark" or "skin" -> material.
func _pick(v) -> Material:
	if v is String:
		match v:
			"team": return _team_mat
			"team_dark": return _team_dark
			"skin": return _mat(_p.skin)
	return _mat(v) if v is Color else v


func _mat(c: Color, metallic := 0.0, emission := 0.0) -> StandardMaterial3D:
	var key := "%s|%s|%s" % [c, metallic, emission]
	if _mats.has(key): return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = 0.85
	m.metallic = metallic
	if emission > 0.0:
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = emission
	_mats[key] = m
	return m


func _box(parent: Node3D, size: Vector3, pos: Vector3, look, rot := Vector3.ZERO) -> MeshInstance3D:
	var bm := BoxMesh.new()
	bm.size = size
	return _mesh(parent, bm, pos, look, rot)


func _cyl(parent: Node3D, top: float, bottom: float, h: float, pos: Vector3, look, rot := Vector3.ZERO) -> MeshInstance3D:
	var cm := CylinderMesh.new()
	cm.top_radius = top
	cm.bottom_radius = bottom
	cm.height = h
	cm.radial_segments = 16
	cm.rings = 1
	return _mesh(parent, cm, pos, look, rot)


func _mesh(parent: Node3D, m: Mesh, pos: Vector3, look, rot: Vector3) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = m
	mi.material_override = _pick(look)
	mi.position = pos
	mi.rotation = rot
	parent.add_child(mi)
	return mi


# =============================================================================================
#  Weapon in hand
# =============================================================================================

## What kind of pose a weapon needs.
func _kind_of(w: Node) -> String:
	if w == null: return "none"
	if w.get("left_gun") != null: return "dual"
	if w.get("melee_range") != null: return "melee"
	if w.has_method("bot_aim_lift"): return "thrown"
	if w.has_method("is_self_use"): return "pistol"
	return "long"


func _on_weapon_changed(w: Node) -> void:
	_weapon = w
	_switch = 1.0
	_since_action = 0.0
	_rebuild_props.call_deferred()


## Swaps the prop in the hands for a copy of the current weapon's first-person model.
func _rebuild_props() -> void:
	for root in [_root_r, _root_l]:
		for c in root.get_children(): c.queue_free()
	_flashes.clear()
	_kind = _kind_of(_weapon)
	_two_hands = false
	match _kind:
		"long":
			_grip_r = Vector3(0.16, -0.1, -0.24)
			_l_off = Vector3(-0.12, 0.03, -0.25)
			_two_hands = true
		"dual":
			_grip_r = Vector3(0.2, -0.06, -0.44)
			_grip_l = Vector3(-0.2, -0.06, -0.44)
		"pistol":
			_grip_r = Vector3(0.18, -0.08, -0.4)
		"melee":
			_grip_r = Vector3(0.25, -0.14, -0.28)
		"thrown":
			_grip_r = Vector3(0.28, 0.0, -0.12)
		_:
			_grip_r = Vector3(0.26, -0.4, 0.0)
	_root_r.position = _grip_r
	_root_l.position = _grip_l
	if _weapon == null: return
	_layers = _body_layers()
	if _kind == "dual":
		_add_prop(_weapon.get("right_gun"), _root_r, null)
		_add_prop(_weapon.get("left_gun"), _root_l, null)
	else:
		_add_prop(_weapon.get("viewmodel"), _root_r, _weapon.get("_rest_transform"))


## Render layers the body's meshes use (your own body is on a layer your camera skips).
func _body_layers() -> int:
	for g in _spine.get_children():
		if g is GeometryInstance3D: return g.layers
	return 1


func _add_prop(src: Node3D, root: Node3D, rest) -> void:
	if src == null or !is_instance_valid(src): return
	var copy := src.duplicate() as Node3D
	var b: Basis = (rest.basis if rest is Transform3D else src.transform.basis).orthonormalized()
	copy.transform = Transform3D(b, Vector3.ZERO)
	copy.visible = true
	root.add_child(copy)
	var outline = player.get_node_or_null("Outline") if player else null
	for g in copy.find_children("*", "GeometryInstance3D", true, false):
		if !is_instance_valid(g): continue
		if g.has_meta(HULL_META):
			g.get_parent().remove_child(g)
			g.free()
			continue
		g.visible = true
		g.layers = _layers
		if g is GPUParticles3D:
			g.emitting = false
			_flashes.append(g)
		else:
			g.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	if outline and outline.has_method("_add_hull"):
		for mi in copy.find_children("*", "MeshInstance3D", true, false):
			if mi.mesh != null and !mi.has_meta(HULL_META): outline._add_hull(mi)


## WeaponManager tells us about attacks (kind 0) and reloads (kind 1) on every peer.
func _on_visual(_w: Node, kind: int) -> void:
	_since_action = 0.0
	if kind == 0:
		if _kind == "melee" or _kind == "thrown": _swing = 1.0
		else: _kick = 1.0
		for f in _flashes:
			if is_instance_valid(f):
				f.restart()
				f.emitting = true
	else:
		_reload = 1.0


# =============================================================================================
#  Gestures and reactions (call these from anywhere; the animation viewer uses them too)
# =============================================================================================

## Gesture name -> length in seconds.
const GESTURES := {"wave": 1.8, "tip_hat": 1.5, "point": 1.4, "cheer": 1.7, "twirl": 1.3}
## The taunt key (G) plays this gesture for each class.
const CLASS_TAUNT := {"sheriff": "tip_hat", "medic": "wave", "gunslinger": "twirl", "bomber": "cheer", "plain": "wave"}


## Owner's peer: play this class's taunt for everyone (G key).
func taunt() -> void:
	gesture(taunt_gesture())


## The gesture this class uses as its taunt.
func taunt_gesture() -> String:
	return CLASS_TAUNT.get(_outfit_key, "wave")


## Owner's peer: play a gesture on every computer.
func gesture(n: String) -> void:
	if is_multiplayer_authority(): _net_gesture.rpc(n)


@rpc("authority", "call_local", "reliable")
func _net_gesture(n: String) -> void:
	play_gesture(n)


## Plays a gesture on this computer only (no network). Unknown names are ignored.
func play_gesture(n: String) -> void:
	if _hips == null or !GESTURES.has(n) or _dead > 0.0: return
	_gesture = n
	_g_t = 0.0


## Hit reaction: the upper body jolts back and to one side. side: -1 left, 1 right, 0 random.
func play_flinch(side := 0.0) -> void:
	_flinch = 1.0
	_flinch_side = side if side != 0.0 else (-1.0 if randf() < 0.5 else 1.0)


## Death: knees give way, then the body falls backwards or to a side and lies there for a few
## seconds before disappearing. The body is detached from the player (top_level) so the corpse
## stays put even when the player node is moved for the respawn.
func play_death() -> void:
	if _hips == null: return
	# Never seen alive (e.g. joined a round while dead): nothing to animate, just hide.
	if _visible_for < 0.3:
		visible = false
		return
	var xf := global_transform
	top_level = true
	global_transform = xf
	_death_xf = xf
	_dead = 0.001
	_death_dir = randi() % 3
	_gesture = ""
	_root_r.visible = false
	_root_l.visible = false


## Back to normal after a death (respawn) - also usable as a "reset everything" in the viewer.
func reset_pose() -> void:
	if _hips == null: return
	_dead = 0.0
	top_level = false
	transform = _rest_xf
	visible = true
	_root_r.visible = true
	_root_l.visible = true
	_gesture = ""
	_flinch = 0.0
	_land = 0.0
	_visible_for = 0.0
	_vel = Vector3.ZERO
	if player:
		_last_pos = player.global_position
		var hp = player.get("health")
		if hp != null: _last_health = hp


# =============================================================================================
#  Animation (every frame, every peer)
# =============================================================================================

func _unhandled_input(event: InputEvent) -> void:
	# G = taunt, only for the person controlling this player.
	if player == null or _hips == null or !is_multiplayer_authority() or player.get("is_bot"): return
	if player.get("is_dead") or !player.get("input_enabled"): return
	if event.is_action_pressed("taunt") and !event.is_echo():
		taunt()


func _process(delta: float) -> void:
	if player == null or _hips == null: return
	if !is_visible_in_tree():
		_last_pos = player.global_position
		_visible_for = 0.0
		return
	_t += delta
	_visible_for += delta
	_since_action += delta
	if _dead > 0.0:
		_animate_death(delta)
		return

	# --- What is the player doing? -----------------------------------------------------------
	# Movement comes from how far the body moved (works for remote players too, whose velocity
	# isn't synced). Smoothed, because network updates arrive in steps.
	var pos := player.global_position
	var v := (pos - _last_pos) / maxf(delta, 0.0001)
	_last_pos = pos
	if v.length() > 25.0: v = Vector3.ZERO      # respawn teleport
	_vel = _vel.lerp(v, 1.0 - exp(-10.0 * delta))
	var local: Vector3 = player.global_basis.inverse() * Vector3(_vel.x, 0, _vel.z)
	# In the air = moving up or down noticeably (same test on every peer).
	var airborne := absf(_vel.y) > 1.2
	var crouch_target := 0.0
	if _head_node: crouch_target = clampf(-_head_node.position.y / 0.7, 0.0, 1.0)
	# Animation viewer overrides (Scenes/Debug/animation_viewer.gd).
	if debug.has("velocity"): local = debug["velocity"]
	if debug.has("air"): airborne = debug["air"]
	if debug.has("crouch"): crouch_target = debug["crouch"]
	var speed := local.length()
	var move := clampf(speed / 6.0, 0.0, 1.0)
	var fwd := -local.z / maxf(speed, 0.01)
	var side := local.x / maxf(speed, 0.01)
	var walk_speed: float = player.get("walk_speed") if player.get("walk_speed") != null else 7.0
	_sprint = move_toward(_sprint, 1.0 if speed > walk_speed * 1.1 and !airborne else 0.0, delta * 5.0)
	_crouch = move_toward(_crouch, crouch_target, delta * 5.0)
	# Landing: a short dip after being in the air for a moment.
	if airborne: _air_time += delta
	else:
		if _air_time > 0.3: _land = 1.0
		_air_time = 0.0
	_air = move_toward(_air, 1.0 if airborne else 0.0, delta * 6.0)
	_land = move_toward(_land, 0.0, delta * 4.0)
	# Took damage (health is synced to every peer) -> flinch.
	var hp = player.get("health")
	if hp != null:
		if hp < _last_health: play_flinch()
		_last_health = hp
	# Idle: standing still and not shooting for a while -> look around, shift weight.
	var idle_target := 1.0 if speed < 0.4 and !airborne and _since_action > 2.5 and _gesture == "" and _crouch < 0.1 else 0.0
	_idle = move_toward(_idle, idle_target, delta * 0.8)
	# Medic call (E): wave an arm over the head while the speech bubble shows.
	var calling := false
	var call_until = player.get("medic_call_until")
	if call_until != null: calling = Time.get_ticks_msec() / 1000.0 < call_until
	_call = move_toward(_call, 1.0 if calling else 0.0, delta * 5.0)
	_phase = fmod(_phase + delta * speed * (2.7 - 0.45 * _sprint) * (1.0 + 0.6 * _crouch), TAU)
	_kick = move_toward(_kick, 0.0, delta * 7.0)
	_reload = move_toward(_reload, 0.0, delta * 1.6)
	_swing = move_toward(_swing, 0.0, delta * 3.2)
	_flinch = move_toward(_flinch, 0.0, delta * 4.0)
	_switch = move_toward(_switch, 0.0, delta * 3.0)

	# --- Legs ----------------------------------------------------------------------------------
	# Squat angle for crouching / the landing dip: thighs forward and shins back by the same
	# angle keeps the feet under the hips while the hips drop.
	var drop := 0.6 * _crouch + 0.14 * _land
	var sq := acos(clampf(1.0 - drop / (THIGH + SHIN), -1.0, 1.0))
	var amp := 0.65 * (1.0 + 0.3 * _sprint) * (1.0 - 0.45 * _crouch)
	for i in 2:
		var ph := _phase + PI * i
		var swing := sin(ph) * amp * move
		var hx := swing * fwd + sq
		var hz := swing * side * 0.6 + (-0.04 if i == 0 else 0.04) * (1.0 + 2.0 * _crouch)
		var kx := -maxf(0.0, cos(ph)) * move * (1.0 + 0.3 * _sprint) - 0.05 - sq * 2.0
		# Jump pose: one knee up, the other trailing (a crouch-jump tucks instead).
		var air := _air * (1.0 - _crouch)
		hx = lerpf(hx, 0.75 if i == 0 else 0.15, air)
		kx = lerpf(kx, -1.25 if i == 0 else -0.45, air)
		_leg_hip[i].rotation = Vector3(hx, 0, hz)
		_leg_knee[i].rotation.x = kx
	_hips.position = Vector3(sin(_t * 0.6) * 0.025 * _idle, HIP_Y - (THIGH + SHIN) * (1.0 - cos(sq)) \
		- absf(sin(_phase)) * (0.045 + 0.03 * _sprint) * move - 0.05 * _air * (1.0 - _crouch), 0)

	# --- Upper body ----------------------------------------------------------------------------
	var pitch := 0.0
	var cam: Node3D = player.get("camera")
	if cam: pitch = clampf(cam.rotation.x, -1.4, 1.4)
	var lean := -move * fwd * (0.12 + 0.12 * _sprint) - 0.45 * _crouch - 0.18 * _land
	var fl := _flinch * _flinch
	var look_around := sin(_t * 0.45) * 0.4 * _idle
	_spine.rotation = Vector3(pitch * 0.3 + lean + sin(_t * 1.6) * 0.012 + 0.25 * fl,
		look_around * 0.3, -move * side * 0.06 + sin(_t * 0.6) * 0.03 * _idle + 0.2 * fl * _flinch_side)
	_neck.rotation = Vector3(pitch * 0.45 - lean * 0.8 + 0.3 * fl, look_around * 0.7, 0)
	_hat.position = Vector3(0, 0.27, 0)
	_hat.rotation = Vector3.ZERO
	# The gun follows the look direction; sprinting carries it low, idling relaxes it a bit.
	var aim_pitch := pitch
	if _kind in ["long", "dual", "pistol"]: aim_pitch = lerpf(pitch, -0.75, _sprint * 0.85)
	aim_pitch -= 0.3 * _idle
	_aim.rotation = Vector3(aim_pitch - _spine.rotation.x, -_spine.rotation.y, -_spine.rotation.z)

	# --- Weapon motion: recoil, reload, swings, weapon switch ------------------------------------
	var k := _kick * _kick
	var r := smoothstep(0.0, 0.35, _reload)
	var sw := sin((1.0 - _swing) * PI) if _swing > 0.0 else 0.0
	var draw := _switch * _switch
	var bob := Vector3(0, -absf(sin(_phase)) * 0.02 * move, 0)
	_root_r.position = _grip_r + Vector3(0, 0.02 * k, 0.07 * k) + bob + Vector3(0, -0.3, 0.15) * draw
	_root_r.rotation = Vector3(0.35 * k - 0.5 * r - 1.1 * draw, 0, -0.55 * r)
	if _kind == "melee":
		_root_r.position += Vector3(-0.3, 0.08, -0.12) * sw
		_root_r.rotation += Vector3(-1.3 * sw, 0.6 * sw, 0)
	elif _kind == "thrown":
		_root_r.position += Vector3(-0.12, -0.08, -0.45) * sw
		_root_r.rotation += Vector3(-1.1 * sw, 0, 0)
	_root_l.position = _grip_l + Vector3(0, 0.02 * k, 0.07 * k) + bob + Vector3(0, -0.3, 0.15) * draw
	_root_l.rotation = Vector3(0.35 * k - 0.5 * r - 1.1 * draw, 0, 0.55 * r)

	# --- Hands ---------------------------------------------------------------------------------
	# Right hand on the grip; left hand on the forend (long guns), on the second gun (dual), or
	# swinging freely with the walk.
	var gl = null           # gesture override for the left hand (spine space), or null
	var gr = null           # ...and the right hand
	var ge := 0.0           # how strongly the gesture overrides (fades in and out)
	if _gesture != "":
		_g_t += delta
		var u: float = _g_t / float(GESTURES[_gesture])
		if u >= 1.0:
			_gesture = ""
		else:
			ge = smoothstep(0.0, 0.15, u) * (1.0 - smoothstep(0.8, 1.0, u))
			var res := _gesture_pose(_gesture, u, ge)
			gl = res[0]
			gr = res[1]
	var to_spine := _aim.transform
	var want_r: Vector3 = to_spine * _root_r.position if _kind != "none" else _free_hand(1, move)
	var want_l: Vector3
	if _two_hands and !(_gesture == "twirl"):
		var off := _l_off.lerp(Vector3(-0.05, -0.08, -0.12), r)   # reload: hand under the action
		want_l = to_spine * (_root_r.transform * off)
	elif _kind == "dual":
		want_l = to_spine * _root_l.position
	else:
		want_l = _free_hand(0, move)
	if gr != null: want_r = want_r.lerp(gr, ge)
	if gl != null: want_l = want_l.lerp(gl, ge)
	if _call > 0.0:
		var sh: Vector3 = _arm_shoulder[0].position
		var wave := sin(_t * 11.0) * 0.1
		want_l = want_l.lerp(sh + Vector3(-0.12 + wave, 0.5, -0.12), _call)
	var f := 1.0 - exp(-20.0 * delta)
	_hand_r = _hand_r.lerp(want_r, f)
	_hand_l = _hand_l.lerp(want_l, f)
	_solve_arm(1, _hand_r)
	_solve_arm(0, _hand_l)


## Hand targets (spine space) for a gesture at progress u (0..1); also moves props/hat/head.
## Returns [left hand or null, right hand or null].
func _gesture_pose(n: String, u: float, e: float) -> Array:
	var sh_l: Vector3 = _arm_shoulder[0].position
	var sh_r: Vector3 = _arm_shoulder[1].position
	match n:
		"wave":
			_neck.rotation.z += 0.15 * e
			return [sh_l + Vector3(-0.18 + sin(u * TAU * 3.0) * 0.13, 0.42, -0.12), null]
		"point":
			_neck.rotation.y += 0.2 * e
			_spine.rotation.y += 0.15 * e
			return [sh_l + Vector3(0.1, 0.1, -0.56), null]
		"tip_hat":
			# Hand up to the front of the brim, then a nod while the hat lifts and tips.
			var b := sin(clampf((u - 0.25) / 0.5, 0.0, 1.0) * PI)
			_hat.position += Vector3(0, 0.05, -0.02) * b
			_hat.rotation.x -= 0.4 * b
			_neck.rotation.x -= 0.3 * b
			var brim := _neck.transform * (_hat.position + Vector3(-0.06, 0.0, -0.17))
			return [brim, null]
		"cheer":
			# Both arms up, pumping; the weapon goes up with the right hand.
			var pump := sin(u * TAU * 2.0) * 0.06
			_spine.rotation.x += 0.15 * e
			var up_r := sh_r + Vector3(0.12, 0.5 + pump, -0.05)
			var up_l := sh_l + Vector3(-0.12, 0.5 - pump, -0.05)
			var inv := _aim.transform.affine_inverse()
			_root_r.position = _root_r.position.lerp(inv * up_r, e)
			_root_r.rotation.x = lerpf(_root_r.rotation.x, 1.3, e)
			if _kind == "dual":
				_root_l.position = _root_l.position.lerp(inv * up_l, e)
				_root_l.rotation.x = lerpf(_root_l.rotation.x, 1.3, e)
			return [up_l, up_r]
		"twirl":
			# Spin the gun(s) twice around the trigger finger.
			var spin := -TAU * 2.0 * smoothstep(0.1, 0.85, u)
			_root_r.rotation.x += spin
			if _kind == "dual": _root_l.rotation.x += spin
			return [null, null]
	return [null, null]


## Death: knees buckle, then the body tips over around the feet and settles with a small bounce.
func _animate_death(delta: float) -> void:
	_dead += delta
	var buckle := smoothstep(0.0, 0.25, _dead)
	var fall := clampf((_dead - 0.12) / 0.5, 0.0, 1.0)
	fall = fall * fall                                   # speeds up like falling
	var bounce := sin(clampf((_dead - 0.62) / 0.25, 0.0, 1.0) * PI) * 0.07
	var axis: Vector3 = [Vector3.RIGHT, Vector3.FORWARD, Vector3.BACK][_death_dir]
	global_transform = _death_xf * Transform3D(Basis(axis, fall * 1.5 - bounce), Vector3.UP * 0.13 * fall)
	var sq := 0.55 * buckle * (1.0 - fall)
	for i in 2:
		_leg_hip[i].rotation = Vector3(sq + (0.25 if i == 0 else -0.1) * fall, 0, (-0.15 if i == 0 else 0.15) * fall)
		_leg_knee[i].rotation.x = -2.0 * sq - (0.4 if i == 0 else 0.1) * fall
	_hips.position = Vector3(0, HIP_Y - (THIGH + SHIN) * (1.0 - cos(sq)), 0)
	_spine.rotation = Vector3(-0.35 * buckle * (1.0 - fall) + 0.15 * fall, 0, 0)
	_neck.rotation = Vector3(0.45 * fall, 0, 0.25 * fall * (1.0 if _death_dir == 1 else -1.0))
	var f := 1.0 - exp(-12.0 * delta)
	for i in 2:
		var s := -1.0 if i == 0 else 1.0
		var limp: Vector3 = _arm_shoulder[i].position + Vector3(s * (0.15 + 0.35 * fall), -0.5 + 0.35 * fall, 0.1)
		if i == 0: _hand_l = _hand_l.lerp(limp, f)
		else: _hand_r = _hand_r.lerp(limp, f)
	_solve_arm(1, _hand_r)
	_solve_arm(0, _hand_l)
	if _dead > 3.5: visible = false          # the corpse disappears; reset_pose() brings it back


## Hanging hand position for a free arm (spine space), swinging opposite to the same-side leg.
## Sprinting pumps the arms with bent elbows.
func _free_hand(i: int, move: float) -> Vector3:
	var s := -1.0 if i == 0 else 1.0
	var swing := sin(_phase) * (0.22 + 0.16 * _sprint) * move * (1.0 if i == 0 else -1.0)
	var lift := Vector3(0, 0.25, -0.1) * _air + Vector3(0, 0.14, -0.08) * _sprint
	return _arm_shoulder[i].position + Vector3(s * 0.06, -0.54, swing) + lift


## Two-bone IK: turns shoulder i and its elbow so the hand reaches `target` (spine space).
## The elbow bends toward `pole` (down, out and back), like a person holding something.
func _solve_arm(i: int, target: Vector3) -> void:
	var sh := _arm_shoulder[i]
	var s := -1.0 if i == 0 else 1.0
	var l1 := UPPER_ARM
	var l2 := FOREARM + HAND_REACH
	var d := target - sh.position
	var dist := clampf(d.length(), 0.08, l1 + l2 - 0.002)
	var dir := d.normalized() if d.length() > 0.001 else Vector3.DOWN
	var pole := Vector3(s * 0.6, -1.0, 0.35).normalized()
	var n := dir.cross(pole)
	if n.length() < 0.001: n = dir.cross(Vector3.FORWARD)
	n = n.normalized()
	# Law of cosines: angle at the shoulder (between target line and upper arm) and at the elbow.
	var a := acos(clampf((l1 * l1 + dist * dist - l2 * l2) / (2.0 * l1 * dist), -1.0, 1.0))
	var b := acos(clampf((l1 * l1 + l2 * l2 - dist * dist) / (2.0 * l1 * l2), -1.0, 1.0))
	var upper := dir.rotated(n, a)            # upper arm direction
	var y := -upper                           # the arm boxes hang along the joint's -Y
	sh.basis = Basis(n, y, n.cross(y))
	_arm_elbow[i].basis = Basis(Vector3.RIGHT, -(PI - b))

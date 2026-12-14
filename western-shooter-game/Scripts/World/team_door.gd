@tool
extends AnimatableBody3D
## Team door: slides open sideways when a living player of its team comes near, and slides
## shut again when they've gone. Enemies can't open it - but if one is standing in the doorway
## when it wants to close, it waits, so nobody gets crushed or stuck inside it.
##
## Made by func_godot from the TrenchBroom entity "func_moving_obj"
## (TrenchBrooms/fgd/solid/moving_object.tres has this script as its script_class).
## Every brush entity becomes one door panel. Panels next to each other (a double door) pair up
## automatically: they share one trigger area in the middle of the doorway and slide apart.
##
## Entity properties (all optional - the defaults work for a normal spawn door):
##   team           -1 = whichever team's spawn points are closest (default), 0 = Red, 1 = Blue
##   trigger_range  how close (metres, measured from the middle of the doorway) a teammate must be
##   move_direction which way it slides, in Godot axes (e.g. "1 0 0"). 0 0 0 = automatic:
##                  along the panel's width, away from the middle of the doorway
##   move_distance  how far it slides, in metres. 0 = automatic (its own width, minus a little)
##   move_time      seconds to open or close. 0 = 0.45
##
## @tool so it behaves the same in the editor; the door logic itself is skipped in the editor
## (see _physics_process), so the doors stay put while you edit.
##
## No networking needed: every computer opens and closes its own copy from where the players
## are (positions are already synced). That way the door opens instantly for the person
## walking up to it, with no network delay.

## Filled by func_godot when the map is built (and saved in the scene), read at start-up.
## func_godot sets this property directly, so the script needs no method for it - that also works
## when the editor hasn't loaded the script as a tool script (it then calls no method on us).
@export var func_godot_properties: Dictionary = {}

const DEFAULT_RANGE := 3.0
const DEFAULT_TIME := 0.45
## Panels whose centres are closer than this are treated as one double door.
const PAIR_DISTANCE := 4.5

## 0 Red, 1 Blue (-1 until worked out). Not called "team": lots of game code treats anything
## with a "team" property as a player.
var door_team := -1
var trigger_range := DEFAULT_RANGE

var _setup_done := false
var _closed_pos := Vector3.ZERO     # global position when closed
var _open_offset := Vector3.ZERO    # closed -> open
var _closed_box := AABB()           # the panel's space when closed (to see if someone is in the doorway)
var _center := Vector3.ZERO         # middle of the doorway (shared by paired panels)
var _move_time := DEFAULT_TIME
var _t := 0.0                       # 0 = closed, 1 = open
var _level: Node


## Lets other panels recognise us when pairing up.
func is_team_door() -> bool:
	return true


## Every physics frame on every computer: open if a teammate is near, otherwise close
## (unless someone is standing in the doorway).
func _physics_process(delta: float) -> void:
	if Engine.is_editor_hint(): return
	# Set up on the first physics frame rather than in _ready(): by then every panel, the
	# spawn points and the map-build properties all exist.
	if !_setup_done: _setup()
	if _level == null: return
	var target := 1.0 if _teammate_near() else 0.0
	if target < _t and _someone_in_doorway(): target = _t      # wait, don't crush anyone
	_t = move_toward(_t, target, delta / _move_time)
	var eased := _t * _t * (3.0 - 2.0 * _t)                     # smooth start and stop
	global_position = _closed_pos + _open_offset * eased


func _setup() -> void:
	_setup_done = true
	_closed_pos = global_position
	var props := func_godot_properties
	var box := _local_box()
	_closed_box = global_transform * box
	trigger_range = float(props.get("trigger_range", DEFAULT_RANGE))
	if trigger_range <= 0.0: trigger_range = DEFAULT_RANGE
	_move_time = float(props.get("move_time", 0.0))
	if _move_time <= 0.0: _move_time = DEFAULT_TIME
	_level = _find_level()

	# Double doors: find the other panel(s) right next to us and use the middle of all of them.
	var panels := [self]
	for n in get_parent().get_children():
		if n != self and n.has_method("is_team_door") and n.global_position.distance_to(global_position) < PAIR_DISTANCE:
			panels.append(n)
	_center = Vector3.ZERO
	for p in panels: _center += p.global_position
	_center /= panels.size()

	# Which way and how far to slide.
	var dir: Vector3 = props.get("move_direction", Vector3.ZERO)
	var dist := float(props.get("move_distance", 0.0))
	var axis := Vector3.RIGHT if box.size.x >= box.size.z else Vector3.BACK   # along the width
	var width: float = box.size.x if box.size.x >= box.size.z else box.size.z
	if dir.length() < 0.001:
		axis = (global_basis * axis).normalized()
		var away := global_position - _center
		away.y = 0.0
		dir = axis * (1.0 if away.length() < 0.05 or axis.dot(away) >= 0.0 else -1.0)
	if dist <= 0.0: dist = maxf(width - 0.1, 0.1)
	_open_offset = dir.normalized() * dist

	# Team: from the property, or the team whose spawn points are closest.
	door_team = int(props.get("team", -1))
	if door_team < 0: door_team = _nearest_spawn_team()


## The panel's bounding box in its own space (from its mesh or collision shapes).
func _local_box() -> AABB:
	var box := AABB()
	var first := true
	for c in get_children():
		var b := AABB()
		if c is MeshInstance3D and c.mesh: b = c.transform * c.get_aabb()
		elif c is CollisionShape3D and c.shape: b = c.transform * c.shape.get_debug_mesh().get_aabb()
		else: continue
		box = b if first else box.merge(b)
		first = false
	return box


## The level script (multiplayer_test_scene.gd) - it knows the players and spawn points.
func _find_level() -> Node:
	var n := get_parent()
	while n and !n.has_method("_players"): n = n.get_parent()
	return n


## 0 if Red's spawn points are closer, 1 if Blue's (Red if the level has none).
func _nearest_spawn_team() -> int:
	if _level == null: return 0
	var best := INF
	var best_team := 0
	for t in [["Red", 0], ["Blue", 1]]:
		var holder: Node = _level.get_node_or_null("SpawnPoints/" + t[0])
		if holder == null: continue
		for m in holder.get_children():
			if m is Node3D:
				var d: float = m.global_position.distance_to(_center)
				if d < best:
					best = d
					best_team = t[1]
	return best_team


## True if a living player who may open this door is within trigger_range of the doorway.
## In free-for-all modes (teams 100+) anyone may open it.
func _teammate_near() -> bool:
	for p in _level._players():
		if p.is_dead: continue
		if p.team < 100 and p.team != door_team: continue
		var d: Vector3 = p.global_position + Vector3.UP - _center
		if Vector2(d.x, d.z).length() < trigger_range and absf(d.y) < 3.0:
			return true
	return false


## True if any living player (either team) is standing where the closed door would be.
func _someone_in_doorway() -> bool:
	var space := _closed_box.grow(0.6)
	for p in _level._players():
		if !p.is_dead and space.intersects(AABB(p.global_position - Vector3(0.5, 0, 0.5), Vector3(1, 2, 1))):
			return true
	return false

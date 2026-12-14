extends Node3D
## A spider that wanders around the map with a procedural walk cycle.
##
## The model (models/Spider_free/Spider(no-rigged).fbx) has no skeleton or animations - it's one
## solid mesh. So on load this script works out which leg every vertex belongs to (from its
## direction and distance from the body) and writes that into a copy of the mesh. The shader
## spider_walk.gdshader then swings and lifts the legs in the vertex stage on the GPU. The
## prepared mesh is built once and shared by every spider.
##
## Movement: picks a random reachable point on the level's navigation mesh, walks there along a
## path (turning smoothly, feet kept on the ground with a ray), waits a moment, picks another.
## Leg speed follows the real movement speed, so the feet don't slide.
##
## It's scenery: no collision, can't be shot, and each computer moves its own spiders (they are
## not synced over the network). Drop Scenes/Creatures/spider.tscn into a level to use it.

const MODEL := preload("res://models/Spider_free/Spider(no-rigged).fbx")
const WALK_SHADER := preload("res://Scripts/Creatures/spider_walk.gdshader")

## Size of the spider. 1.0 = the model's own size (3.6 m leg span - a monster!).
@export var size := 0.4
## Walking speed in m/s at size 1.0 (scaled with size, so small spiders scurry less far per second).
@export var walk_speed := 2.4
## How far from its start point it wanders (metres).
@export var wander_radius := 14.0
## Seconds it stands still between walks (random between these two).
@export var pause_min := 0.8
@export var pause_max := 3.5
## Turning speed (radians per second).
@export var turn_speed := 4.0
## Model units the body moves per full leg cycle (bigger = slower legs for the same speed).
@export var stride := 1.1

# Where each leg points, in degrees clockwise from straight ahead (-Z), as seen from above.
# Right side first (front to back), then the left side mirrored.
const LEG_ANGLES := [35.0, 62.0, 100.0, 138.0, -35.0, -62.0, -100.0, -138.0]
# Centre of the front body part (where the legs meet), in model space.
const HIP_CENTER := Vector3(0, 0.45, -0.05)
const HIP_RADIUS := 0.22   # legs start this far out from HIP_CENTER

static var _shared_mesh: ArrayMesh      # leg-tagged body mesh, built once
static var _shared_eyes: Mesh
static var _shared_eyes_xf := Transform3D()
static var _shared_texture: Texture2D

var _body: MeshInstance3D
var _start := Vector3.ZERO
var _path: PackedVector3Array = []
var _path_i := 0
var _pause_left := 1.0
var _phase := 0.0
var _walk_amount := 0.0
var _speed_now := 0.0


func _ready() -> void:
	_start = global_position
	_pause_left = randf_range(0.2, pause_max)
	_phase = randf() * TAU
	rotation.y = randf() * TAU
	if DisplayServer.get_name() == "headless": return   # dedicated server: nothing to draw
	_build_visuals()


# --- Looks ------------------------------------------------------------------------------------

func _build_visuals() -> void:
	var holder := build_visual(size)
	add_child(holder)
	_body = holder.get_node("Body")


## Makes the spider's looks: a "Model" node (scaled by `size`) holding the "Body" mesh with the
## walk shader and the "Eyes". Also used by the spider enemy (zombie.gd, kind "spider").
## Drive the legs with Body.set_instance_shader_parameter("walk_phase" / "walk_amount", ...).
static func build_visual(p_size: float) -> Node3D:
	if _shared_mesh == null: _prepare_mesh()
	var holder := Node3D.new()
	holder.name = "Model"
	holder.scale = Vector3.ONE * p_size
	var body := MeshInstance3D.new()
	body.name = "Body"
	body.mesh = _shared_mesh
	var mat := ShaderMaterial.new()
	mat.shader = WALK_SHADER
	mat.set_shader_parameter("albedo_tex", _shared_texture)
	body.material_override = mat
	# The legs move in the shader, beyond the mesh's resting bounds: grow the culling box a bit
	# so the spider doesn't vanish at the screen edge.
	body.extra_cull_margin = 0.5
	holder.add_child(body)
	if _shared_eyes:
		var eyes := MeshInstance3D.new()
		eyes.name = "Eyes"
		eyes.mesh = _shared_eyes
		eyes.transform = _shared_eyes_xf
		holder.add_child(eyes)
	return holder


## Copies the model's mesh with the transform from the FBX baked in (so units are metres and
## -Z is forward) and tags every vertex with its leg (see spider_walk.gdshader for the layout).
static func _prepare_mesh() -> void:
	var model: Node3D = MODEL.instantiate()
	var src: MeshInstance3D = model.get_node("Spider")
	var eyes: MeshInstance3D = model.get_node_or_null("Eyes")
	var xf := src.transform
	var nb := xf.basis.inverse().transposed()   # turns normals correctly even with scaling
	var mat = src.get_active_material(0)
	if mat is BaseMaterial3D: _shared_texture = mat.albedo_texture
	var arrays := src.mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	for i in verts.size():
		verts[i] = xf * verts[i]
		if i < normals.size(): normals[i] = (nb * normals[i]).normalized()
	var legs := _label_legs(verts, arrays[Mesh.ARRAY_INDEX])
	var custom := PackedFloat32Array()
	custom.resize(verts.size() * 4)
	var uv2 := PackedVector2Array()
	uv2.resize(verts.size())
	for i in verts.size():
		var p: Vector3 = verts[i]
		var leg: int = legs[i]
		if leg < 0:
			custom[i * 4 + 3] = 0.0   # body
			continue
		var ang := deg_to_rad(LEG_ANGLES[leg])
		var dir := Vector2(sin(ang), -cos(ang))   # x, z
		var pivot := Vector2(HIP_CENTER.x, HIP_CENTER.z) + dir * HIP_RADIUS
		var dist := Vector2(p.x - HIP_CENTER.x, p.z - HIP_CENTER.z).length()
		# Two groups take turns: right 1 & 3 + left 2 & 4, then the other four.
		var group := (leg % 4) % 2 if leg < 4 else 1 - (leg % 4) % 2
		custom[i * 4 + 0] = pivot.x
		custom[i * 4 + 1] = pivot.y
		custom[i * 4 + 2] = PI * group
		custom[i * 4 + 3] = 1.0 if leg < 4 else -1.0
		# Swing: the whole leg turns as one stiff piece around its hip; only the first few cm blend
		# into the body. Measured in 3D from the hip, because the front legs first rise steeply
		# (straight up, so their flat distance hardly grows) - weighting by flat distance would
		# leave that upper part behind and stretch it like a wing.
		var hip3 := Vector3(pivot.x, HIP_CENTER.y, pivot.y)
		uv2[i] = Vector2(smoothstep(0.02, 0.2, p.distance_to(hip3)), clampf((dist - HIP_RADIUS) / 1.6, 0.0, 1.0))
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = null   # tangents would no longer match; not needed
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_CUSTOM0] = custom
	var flags := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	_shared_mesh = ArrayMesh.new()
	_shared_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
	if eyes:
		_shared_eyes = eyes.mesh
		_shared_eyes_xf = eyes.transform
	model.free()


## Gives every vertex a leg number (0-7) or -1 for the body.
## The mesh is one connected piece, so: the leg TIPS are easy to tell apart by direction, and from
## there the label spreads inward along the mesh's edges (breadth-first), stopping at the body
## and at the hip zone.
## That way a whole leg tube gets the same label even close to the body, where direction alone
## would be ambiguous.
static func _label_legs(verts: PackedVector3Array, indices: PackedInt32Array) -> PackedInt32Array:
	var n := verts.size()
	# Neighbours: vertices sharing a triangle edge, plus copies at the same position (UV seams).
	var nbrs := []
	nbrs.resize(n)
	for i in n: nbrs[i] = PackedInt32Array()
	for t in range(0, indices.size(), 3):
		for k in 3:
			var a := indices[t + k]
			var b := indices[t + (k + 1) % 3]
			nbrs[a].append(b)
			nbrs[b].append(a)
	var same_pos := {}
	for i in n:
		var key := Vector3i((verts[i] * 10000.0).round())
		if same_pos.has(key):
			var j: int = same_pos[key]
			nbrs[i].append(j)
			nbrs[j].append(i)
		else:
			same_pos[key] = i
	var label := PackedInt32Array()
	label.resize(n)
	label.fill(-2)   # -2 = not visited yet
	var queue: Array[int] = []
	for i in n:
		if _is_body(verts[i]):
			label[i] = -1
		elif Vector2(verts[i].x - HIP_CENTER.x, verts[i].z - HIP_CENTER.z).length() > 1.12:
			# Out near the tips the direction is clear - but only trust it if the point lies
			# close to one leg's direction (the front legs' knees sit between two directions).
			var leg := _nearest_leg(verts[i])
			var ang := atan2(verts[i].x - HIP_CENTER.x, -(verts[i].z - HIP_CENTER.z))
			if absf(angle_difference(ang, deg_to_rad(LEG_ANGLES[leg]))) < deg_to_rad(12.0):
				label[i] = leg
				queue.append(i)
	var head := 0
	while head < queue.size():
		var v := queue[head]
		head += 1
		# Close to the hips the legs' roots touch each other, so a label could leak from one leg
		# into its neighbour there. Hip-zone vertices take a label but don't pass it on (they sit
		# next to the pivot, so whichever neighbouring leg they follow, they hardly move).
		if Vector2(verts[v].x - HIP_CENTER.x, verts[v].z - HIP_CENTER.z).length() < 0.4: continue
		for w in nbrs[v]:
			if label[w] == -2:
				label[w] = label[v]
				queue.append(w)
	for i in n:
		if label[i] == -2: label[i] = -1   # never reached: treat as body
	return label


## Is this point part of the body (front part, head and fangs, or abdomen)? Model space.
static func _is_body(p: Vector3) -> bool:
	var front := pow(p.x / 0.27, 2) + pow((p.y - 0.48) / 0.2, 2) + pow((p.z + 0.05) / 0.3, 2)
	var rear := pow(p.x / 0.43, 2) + pow((p.y - 0.62) / 0.32, 2) + pow((p.z - 0.65) / 0.62, 2)
	var fangs := p.z < -0.25 and absf(p.x) < 0.15 and p.y > 0.2
	return front < 1.3 or rear < 1.5 or fangs


## The leg whose direction is closest to where point p lies (seen from above).
static func _nearest_leg(p: Vector3) -> int:
	var ang := atan2(p.x - HIP_CENTER.x, -(p.z - HIP_CENTER.z))   # 0 = ahead, + = right
	var best := 0
	var best_d := 999.0
	for i in LEG_ANGLES.size():
		var d := absf(angle_difference(ang, deg_to_rad(LEG_ANGLES[i])))
		if d < best_d:
			best_d = d
			best = i
	return best


# --- Wandering --------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	var moving := false
	if _pause_left > 0.0:
		_pause_left -= delta
		if _pause_left <= 0.0: _pick_destination()
	elif _path_i < _path.size():
		moving = _follow_path(delta)
	else:
		_pause_left = randf_range(pause_min, pause_max)
	# Legs: blend the walk in/out and advance the cycle by the distance actually covered.
	_speed_now = move_toward(_speed_now, walk_speed * size if moving else 0.0, delta * 6.0)
	_walk_amount = move_toward(_walk_amount, 1.0 if _speed_now > 0.05 else 0.0, delta * 4.0)
	_phase = fmod(_phase + _speed_now * delta / (stride * size) * TAU, TAU * 1000.0)
	if _body:
		_body.set_instance_shader_parameter("walk_phase", _phase)
		_body.set_instance_shader_parameter("walk_amount", _walk_amount)


## New random goal on the navigation mesh within wander_radius of where the spider started.
func _pick_destination() -> void:
	_path = PackedVector3Array()
	_path_i = 0
	var map := get_world_3d().navigation_map
	if NavigationServer3D.map_get_iteration_id(map) == 0:   # navmesh not baked yet: try again soon
		_pause_left = 1.0
		return
	for attempt in 8:
		var target := _start + Vector3(randf_range(-1, 1), 0, randf_range(-1, 1)) * wander_radius
		target = NavigationServer3D.map_get_closest_point(map, target)
		var path := NavigationServer3D.map_get_path(map, global_position, target, true)
		if path.size() >= 2 and global_position.distance_to(target) > 2.0:
			_path = path
			_path_i = 1
			return
	_pause_left = randf_range(pause_min, pause_max)


## Walks toward the next path corner. Returns true while it is moving.
func _follow_path(delta: float) -> bool:
	var goal := _path[_path_i]
	var to := goal - global_position
	to.y = 0.0
	if to.length() < 0.3:
		_path_i += 1
		return _path_i < _path.size()
	# Turn toward the goal; only walk forward once roughly facing it (spiders turn on the spot).
	var want := atan2(-to.x, -to.z)   # yaw that makes -Z point along `to`
	var diff := angle_difference(rotation.y, want)
	rotation.y += clampf(diff, -turn_speed * delta, turn_speed * delta)
	if absf(diff) > 0.9: return true   # turning in place still moves the legs
	var step := minf(_speed_now * delta, to.length())
	global_position += -global_transform.basis.z * step
	_stick_to_ground()
	return true


## Keeps the feet on the floor (stairs, ramps): ray straight down from a bit above.
func _stick_to_ground() -> void:
	var from := global_position + Vector3.UP * 0.8
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * 2.5, 1)   # world only
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if !hit.is_empty(): global_position.y = hit.position.y

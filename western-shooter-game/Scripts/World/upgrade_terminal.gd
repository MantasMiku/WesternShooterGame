extends Node3D
## Wave Survival: an upgrade terminal - an old TV on a table (models from RetroModelPack).
## wave_survival.gd puts one on every ComputerPoints marker; players walk up and press F to buy
## upgrades there. This script is only the look and the collision; the buying is in
## wave_survival.gd (the server checks every purchase).
##
## The markers have no rotation, so the terminal turns its screen away from the nearest wall
## (rays in 8 directions) - the table stands with its back to the wall, facing the room.

const TV_SCENE := "res://models/RetroModelPack/Tv/Tv.fbx"
const TABLE_SCENE := "res://models/RetroModelPack/Tabel/Tabel.fbx"
const TV_TEX := "res://models/RetroModelPack/Tv/Tv.png"
const TABLE_TOP_TEX := "res://models/RetroModelPack/Tabel/Tabel.png"
const TABLE_FRAME_TEX := "res://models/RetroModelPack/Tabel/TabelFrame.png"
const TABLE_SCALE := 0.6       ## the model is 1.3 m tall; this makes a 0.78 m desk
const TV_SCALE := 0.4
## Model numbers (measured from the .fbx files): how far below its origin each model's bottom is,
## and how high the table top is above the table's origin (both before scaling).
const TABLE_BOTTOM := -0.708
const TABLE_TOP := 0.598
const TV_BOTTOM := -0.67
const TV_SIZE := Vector3(1.44, 1.19, 1.38)
const TABLE_SIZE := Vector3(1.69, 1.31, 2.55)   # long side along the model's z

var facing := Vector3.BACK     ## world direction the screen looks at (set in _ready)
var screen_light: OmniLight3D


func _ready() -> void:
	# Rays only see the map's walls once the physics has run a step.
	await get_tree().physics_frame
	facing = _away_from_wall()
	# Local +z = where the screen looks (the TV model's screen faces its +z).
	basis = Basis.looking_at(-facing, Vector3.UP)
	var table_h := (TABLE_TOP - TABLE_BOTTOM) * TABLE_SCALE
	# The table, turned so its long side runs along the wall.
	var table := _model(TABLE_SCENE, TABLE_SCALE)
	if table:
		table.rotation.y = PI * 0.5
		table.position = Vector3(0, -TABLE_BOTTOM * TABLE_SCALE, 0)
	# The TV on top, a bit towards the back edge.
	var tv := _model(TV_SCENE, TV_SCALE)
	if tv:
		tv.position = Vector3(0, table_h - TV_BOTTOM * TV_SCALE, -0.12)
	# One box around both for collision (world layer: blocks players, zombies and bullets).
	var body := StaticBody3D.new()
	body.name = "TerminalBody"
	body.collision_layer = 0b01
	body.collision_mask = 0
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	var tv_h := TV_SIZE.y * TV_SCALE
	shape.size = Vector3(TABLE_SIZE.z * TABLE_SCALE, table_h + tv_h, TABLE_SIZE.x * TABLE_SCALE)
	col.shape = shape
	col.position = Vector3(0, (table_h + tv_h) * 0.5, 0)
	body.add_child(col)
	add_child(body)
	if DisplayServer.get_name() == "headless": return
	# A faint green glow from the screen and a sign over it, so it can be found in the dark.
	screen_light = OmniLight3D.new()
	screen_light.light_color = Color(0.45, 1.0, 0.55)
	screen_light.light_energy = 0.9
	screen_light.omni_range = 3.0
	screen_light.shadow_enabled = false
	screen_light.position = Vector3(0, table_h + tv_h * 0.5, 0.6)
	add_child(screen_light)
	var label := Label3D.new()
	label.text = "UPGRADES\n[F]"
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.font_size = 52
	label.pixel_size = 0.005
	label.outline_size = 12
	label.modulate = Color(0.55, 1.0, 0.6)
	label.position = Vector3(0, table_h + tv_h + 0.45, 0)
	add_child(label)


## Where a player should stand to use it (in front of the screen), on the floor.
func use_point() -> Vector3:
	return global_position + facing * 1.0


func _model(path: String, s: float) -> Node3D:
	var scene: PackedScene = load(path) as PackedScene
	if scene == null:
		push_warning("[waves] terminal model missing: %s" % path)
		return null
	var m: Node3D = scene.instantiate()
	m.scale = Vector3.ONE * s
	add_child(m)
	# The .fbx files come without their textures, so put them on here.
	for mi: MeshInstance3D in m.find_children("*", "MeshInstance3D", true, false):
		var tex := TV_TEX
		if path == TABLE_SCENE:
			tex = TABLE_TOP_TEX if mi.name == "Plane" else TABLE_FRAME_TEX
		var mat := StandardMaterial3D.new()
		mat.albedo_texture = load(tex)
		mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		mi.material_override = mat
	return m


## Direction pointing away from the closest wall around the marker (flat). Default: +z.
func _away_from_wall() -> Vector3:
	var space := get_world_3d().direct_space_state
	var from := global_position + Vector3.UP * 1.0
	var best := INF
	var out := Vector3.BACK
	for i in 8:
		var dir := Vector3.FORWARD.rotated(Vector3.UP, TAU * i / 8.0)
		var q := PhysicsRayQueryParameters3D.create(from, from + dir * 6.0, 0b01)
		var hit := space.intersect_ray(q)
		if hit.is_empty(): continue
		var d: float = from.distance_to(hit.position)
		if d < best:
			best = d
			var n: Vector3 = hit.normal
			n.y = 0.0
			out = n.normalized() if n.length() > 0.1 else -dir
	return out

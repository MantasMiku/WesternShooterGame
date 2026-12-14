extends Node
## Keeps a big indoor level cheap to draw. Added by a game mode on every computer that renders
## (not on a dedicated server).
##
## 1. Lamp shadow budget. A shadow-casting point light draws everything around it six times
##    (once per cube face) - and again whenever anything in its range moves. With 27 lamps that
##    was ~85 % of all draw calls (and ~2300 calls with a wave of zombies). Only the nearest
##    lamps keep their shadows (how many depends on the graphics quality setting: 8 / 4 / 0); the rest still light the
##    room, just without shadows. Lamps already fade their shadows out at ~20 m, so the swap
##    happens where you can't see it.
## 2. Occlusion culling. Builds an occluder from the map's own walls, so zombies, lamps and
##    pickups behind walls aren't drawn at all. (See-through grates are left out of it.)
##    Needs Project Settings > Rendering > Occlusion Culling > Use Occlusion Culling = on.

const GameSettings = preload("res://Scripts/Global/game_settings.gd")
const SHADOW_RANGE := 28.0      ## Lamps further than this never cast shadows.
const UPDATE_EVERY := 0.2       ## Seconds between re-picking which lamps get shadows.

var _lights: Array[OmniLight3D] = []
var _cd := 0.0


func _ready() -> void:
	var level := get_parent().get("level") as Node
	if level == null: level = get_tree().current_scene
	# Lamps that are allowed to cast shadows at all (their own cast_shadows switch).
	var lamps := level.get_node_or_null("Lamps")
	if lamps:
		for lamp in lamps.get_children():
			if lamp.get("cast_shadows") == false: continue
			var l := lamp.get_node_or_null("Light") as OmniLight3D
			if l: _lights.append(l)
	_build_occluder(level)


func _process(delta: float) -> void:
	_cd -= delta
	if _cd > 0.0 or _lights.is_empty(): return
	_cd = UPDATE_EVERY
	var cam := get_viewport().get_camera_3d()
	if cam == null: return
	var from := cam.global_position
	var budget := GameSettings.shadow_lamp_budget()
	var order := _lights.duplicate()
	order.sort_custom(func(a, b): return from.distance_squared_to(a.global_position) < from.distance_squared_to(b.global_position))
	for i in order.size():
		var l: OmniLight3D = order[i]
		var want := i < budget and from.distance_to(l.global_position) < SHADOW_RANGE
		if l.shadow_enabled != want: l.shadow_enabled = want


## One occluder made of the map's solid (non see-through) triangles.
func _build_occluder(level: Node) -> void:
	var map := level.get_node_or_null("FuncGodotMap")
	if map == null: return
	for body in map.get_children():
		if !String(body.name).ends_with("worldspawn"): continue
		for mi in body.get_children():
			if !(mi is MeshInstance3D) or mi.mesh == null: continue
			var verts := PackedVector3Array()
			var idx := PackedInt32Array()
			for s in mi.mesh.get_surface_count():
				var mat: Material = mi.get_active_material(s)
				if _see_through(mat): continue
				var a: Array = mi.mesh.surface_get_arrays(s)
				var sv: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
				var base := verts.size()
				verts.append_array(sv)
				if a[Mesh.ARRAY_INDEX] != null:
					for i in (a[Mesh.ARRAY_INDEX] as PackedInt32Array): idx.append(base + i)
				else:
					for i in sv.size(): idx.append(base + i)
			if idx.is_empty(): continue
			var occ := ArrayOccluder3D.new()
			occ.set_arrays(verts, idx)
			var oi := OccluderInstance3D.new()
			oi.name = "MapOccluder"
			oi.occluder = occ
			mi.add_child(oi)


func _see_through(mat: Material) -> bool:
	if mat == null: return false
	# Quake/TrenchBroom convention: "{name" textures are cut-out (grates, fences).
	if mat.resource_path.get_file().begins_with("{"): return true
	if mat is BaseMaterial3D:
		return (mat as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
	return false

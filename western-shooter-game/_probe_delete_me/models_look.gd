extends Node3D
# Throwaway: measures and photographs the Tv and Tabel models. Safe to delete.
func _aabb(n: Node) -> AABB:
	var out := AABB()
	var first := true
	for m in n.find_children("*", "MeshInstance3D", true, false):
		var mi: MeshInstance3D = m
		var b: AABB = mi.global_transform * mi.get_aabb()
		if first: out = b; first = false
		else: out = out.merge(b)
	return out
func _ready():
	var lines := PackedStringArray()
	var env := WorldEnvironment.new(); env.environment = Environment.new(); env.environment.background_mode = Environment.BG_COLOR; env.environment.background_color = Color(0.3,0.3,0.35); env.environment.ambient_light_color = Color(1,1,1); env.environment.ambient_light_energy = 0.6; add_child(env)
	var sun := DirectionalLight3D.new(); sun.rotation_degrees = Vector3(-50, 30, 0); add_child(sun)
	var x := 0.0
	for path in ["res://models/RetroModelPack/Tv/Tv.fbx", "res://models/RetroModelPack/Tabel/Tabel.fbx"]:
		var s: Node3D = load(path).instantiate()
		add_child(s)
		s.position.x = x
		await get_tree().process_frame
		var b := _aabb(s)
		lines.append("%s aabb pos=%s size=%s" % [path, b.position, b.size])
		for m in s.find_children("*", "MeshInstance3D", true, false):
			var mi: MeshInstance3D = m
			var mat = mi.get_active_material(0)
			lines.append("  mesh %s surf=%d mat=%s tex=%s xform=%s" % [mi.name, mi.mesh.get_surface_count(), mat, mat.albedo_texture if mat is BaseMaterial3D else null, mi.global_transform])
		for m in s.find_children("*", "MeshInstance3D", true, false):
			var mi: MeshInstance3D = m
			var mat := StandardMaterial3D.new()
			var tex := "res://models/RetroModelPack/Tv/Tv.png"
			if path.contains("Tabel"): tex = "res://models/RetroModelPack/Tabel/Tabel.png" if mi.name == "Plane" else "res://models/RetroModelPack/Tabel/TabelFrame.png"
			mat.albedo_texture = load(tex)
			mi.material_override = mat
		x += 3.0
	var cam := Camera3D.new(); add_child(cam)
	cam.current = true
	var views := {"pz": Vector3(0, 0.6, 4), "nz": Vector3(0, 0.6, -4), "px": Vector3(4, 0.6, 0), "nx": Vector3(-4, 0.6, 0)}
	for v in views:
		for k in 2:
			var c := Vector3(3.0 * k, 0, 0)
			cam.position = c + views[v]; cam.look_at(c)
			for i in 3: await get_tree().process_frame
			await RenderingServer.frame_post_draw
			get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/models_%s_%d.png" % [v, k])
	var f := FileAccess.open("res://_probe_delete_me/models_look.txt", FileAccess.WRITE); f.store_string("\n".join(lines)); f.close()
	get_tree().quit()

extends Node
# Throwaway: measures where frame time goes in Wave Survival. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var level
var me
var gm
var env: Environment
var out := PackedStringArray()
func _wait(t: float) -> void: await get_tree().create_timer(t).timeout
func _aim(eye: Vector3, target: Vector3) -> void:
	var eye_h: float = me.camera.global_position.y - me.global_position.y
	me.global_position = eye - Vector3(0, eye_h, 0)
	me.velocity = Vector3.ZERO
	var dir := (target - eye).normalized()
	me.rotation.y = atan2(-dir.x, -dir.z)
	me.camera.rotation.x = asin(clampf(dir.y, -1, 1))
## Average over `secs`: fps, CPU frame ms, GPU ms, draw calls, primitives, objects.
func _measure(secs := 2.0) -> Dictionary:
	var vp := get_viewport().get_viewport_rid()
	var n := 0; var gpu := 0.0; var cpu := 0.0; var dc := 0.0; var prim := 0.0; var obj := 0.0; var phys := 0.0; var proc := 0.0
	var t0 := Time.get_ticks_usec(); var frames0 := Engine.get_frames_drawn()
	while Time.get_ticks_usec() - t0 < int(secs * 1e6):
		await get_tree().process_frame
		me.health = me.max_health
		n += 1
		gpu += RenderingServer.viewport_get_measured_render_time_gpu(vp)
		cpu += RenderingServer.viewport_get_measured_render_time_cpu(vp)
		dc += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
		prim += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
		obj += Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)
		phys += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
		proc += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	var el := (Time.get_ticks_usec() - t0) / 1e6
	var fr := Engine.get_frames_drawn() - frames0
	return {fps = fr / el, frame_ms = el * 1000.0 / max(fr, 1), gpu_ms = gpu / n, rcpu_ms = cpu / n, draws = dc / n, prims = prim / n, objs = obj / n, phys_ms = phys / n, proc_ms = proc / n}
func _fmt(d: Dictionary) -> String:
	return "fps %.0f | frame %.2f ms | GPU %.2f ms | render-CPU %.2f ms | draws %.0f | prims %.0fk | objs %.0f | physics %.2f ms | process %.2f ms" % [d.fps, d.frame_ms, d.gpu_ms, d.rcpu_ms, d.draws, d.prims / 1000.0, d.objs, d.phys_ms, d.proc_ms]
func _lamps(shadows: bool) -> void:
	for l in level.get_node("Lamps").find_children("*", "OmniLight3D", true, false): l.shadow_enabled = shadows
func _ready():
	get_window().size = Vector2i(1600, 900)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 1, "team": 0, "bots": 0, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(6.0)
	gm = level.game_mode
	gm.state_left = 9999.0
	me = level.get_node("1")
	me.frozen = true
	env = level.get_node("WorldEnvironment").environment
	# --- what the scene contains
	var mi: MeshInstance3D = level.get_node("FuncGodotMap/entity_0_worldspawn/entity_0_mesh_instance")
	var verts := 0; var tris := 0
	for s in mi.mesh.get_surface_count():
		var a := mi.mesh.surface_get_arrays(s)
		verts += (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		tris += (a[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3 if a[Mesh.ARRAY_INDEX] != null else verts / 3
	var lights: Array = level.find_children("*", "OmniLight3D", true, false)
	var shadowed := lights.filter(func(l): return l.shadow_enabled).size()
	out.append("map mesh: %d surfaces, %d vertices, %d triangles, AABB %s" % [mi.mesh.get_surface_count(), verts, tris, mi.get_aabb()])
	out.append("collision shapes: %d, omni lights: %d (%d with shadows), fog volumes: %d" % [level.find_children("*", "CollisionShape3D", true, false).size(), lights.size(), shadowed, level.find_children("*", "FogVolume", true, false).size()])
	out.append("env: vol fog %s ssao %s glow %s ssr %s sdfgi %s, shadow atlas %s" % [env.volumetric_fog_enabled, env.ssao_enabled, env.glow_enabled, env.ssr_enabled, env.sdfgi_enabled, get_viewport().positional_shadow_atlas_size])
	var views := {
		"start room": [Vector3(2, 1.6, 1), Vector3(-8, 1.4, 0)],
		"hall (from balcony)": [Vector3(-49.5, 11.6, -22.5), Vector3(-62, 1, -38)],
		"big room / void": [Vector3(-74, 13.6, 1), Vector3(-80, -5, 20)],
		"walkway": [Vector3(-80, 29.7, 25), Vector3(-80, 29.5, -5)],
		"far area (x -120)": [Vector3(-110, 66, 18), Vector3(-150, 70, 18)],
	}
	out.append("\n== baseline per view")
	for k in views:
		_aim(views[k][0], views[k][1]); await _wait(1.0)
		out.append("%-20s %s" % [k, _fmt(await _measure(2.0))])
	# --- cost of each feature, measured in the hall and the big room
	var tests := [
		["baseline", func(): pass],
		["lamp shadows OFF", func(): _lamps(false)],
		["volumetric fog OFF", func(): env.volumetric_fog_enabled = false],
		["SSAO OFF", func(): env.ssao_enabled = false],
		["glow OFF", func(): env.glow_enabled = false],
		["moon shadow OFF", func(): level.get_node("DirectionalLight3D").shadow_enabled = false],
	]
	for vk in ["hall (from balcony)", "big room / void"]:
		out.append("\n== feature cost, view: " + vk)
		_aim(views[vk][0], views[vk][1])
		for tst in tests:
			# reset everything on, then switch one thing off
			_lamps(true); env.volumetric_fog_enabled = true; env.ssao_enabled = true; env.glow_enabled = true
			level.get_node("DirectionalLight3D").shadow_enabled = true
			tst[1].call()
			await _wait(1.0)
			out.append("%-20s %s" % [tst[0], _fmt(await _measure(2.0))])
		_lamps(false); env.volumetric_fog_enabled = false; env.ssao_enabled = false; env.glow_enabled = false
		level.get_node("DirectionalLight3D").shadow_enabled = false
		await _wait(1.0)
		out.append("%-20s %s" % ["ALL of them OFF", _fmt(await _measure(2.0))])
	_lamps(true); env.volumetric_fog_enabled = true; env.ssao_enabled = true; env.glow_enabled = true
	level.get_node("DirectionalLight3D").shadow_enabled = true
	# --- CPU with a full wave (26 zombies)
	gm._start_wave(8)
	for i in 200:
		if gm._alive_count() >= 26 or gm._to_spawn <= 0: break
		gm._to_spawn -= 1; gm._spawn_zombie()
		await get_tree().process_frame
	_aim(Vector3(-50, 1.6, -40), Vector3(-66, 1.2, -35))
	await _wait(4.0)
	out.append("\n== during a wave, %d zombies alive" % gm._alive_count())
	out.append("%-20s %s" % ["hall, wave", _fmt(await _measure(3.0))])
	var f := FileAccess.open("res://_probe_delete_me/perf_check.txt", FileAccess.WRITE); f.store_string("\n".join(out)); f.close()
	get_tree().quit()

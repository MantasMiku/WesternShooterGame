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
const GameSettings = preload("res://Scripts/Global/game_settings.gd")
func _process(_d: float) -> void:
	if me: me.health = me.max_health
func _ready():
	get_window().size = Vector2i(1600, 900)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	var original = GameSettings.get_value("graphics_quality")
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
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://_probe_delete_me/gfx"))
	# the menu row exists?
	var pm = level.find_children("*", "", true, false).filter(func(n): return n.get("graphics") is OptionButton)
	out.append("pause menu graphics row: %s, items: %s" % [pm.size() > 0, (pm[0].graphics.item_count if pm.size() > 0 else 0)])
	# A fixed scene: 26 zombies standing in the hall in front of the camera, frozen.
	var kinds := ["walker", "runner", "brute", "walker", "spider"]
	var n := 0
	for gx in 6:
		for gz in 5:
			if n >= 26: break
			gm._next_zid += 1
			gm._to_all("_z_spawn", [gm._next_zid, kinds[n % kinds.size()], 3, Vector3(-55.0 - gx * 1.8, 0.3, -30.0 - gz * 2.0), false])
			gm._zombies[gm._next_zid].set_physics_process(false)
			n += 1
	_aim(Vector3(-47, 1.7, -34), Vector3(-60, 1.0, -34))
	await _wait(3.0)
	for q in [2, 1, 0]:
		GameSettings.set_value("graphics_quality", q)
		if pm.size() > 0: pm[0]._on_setting_changed(q, "graphics_quality")   # same path as picking it in the menu
		else: GameSettings.apply_graphics()
		await _wait(1.0)
		var lamp_sh: int = level.get_node("Lamps").find_children("*", "OmniLight3D", true, false).filter(func(l): return l.shadow_enabled).size()
		out.append("%-7s ssao %s glow %s moon-shadow %s lamp-shadows %d scale %.2f | %s" % [GameSettings.QUALITY_NAMES[q], env.ssao_enabled, env.glow_enabled, level.get_node("DirectionalLight3D").shadow_enabled, lamp_sh, get_viewport().scaling_3d_scale, _fmt(await _measure(3.0))])
		get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/gfx/q%d.png" % q)
	GameSettings.set_value("graphics_quality", original)
	out.append("restored setting to %s" % original)
	var f := FileAccess.open("res://_probe_delete_me/gfx_check.txt", FileAccess.WRITE); f.store_string("\n".join(out)); f.close()
	get_tree().quit()

extends Node
# Throwaway: takes the Team vs Team screenshots for the thesis. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var level
var me: CharacterBody3D
var gm
var cam: Camera3D
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _aim(eye: Vector3, target: Vector3) -> void:
	var eye_h: float = me.camera.global_position.y - me.global_position.y
	me.global_position = eye - Vector3(0, eye_h, 0)
	me.velocity = Vector3.ZERO
	var dir := (target - eye).normalized()
	me.rotation.y = atan2(-dir.x, -dir.z)
	me.camera.rotation.x = asin(clampf(dir.y, -1, 1))
func _save(n: String) -> void:
	get_viewport().get_texture().get_image().save_png("res://_probe_delete_me/thesis/%s.png" % n)
## Free camera without HUD (for the close-ups).
func _free_cam(eye: Vector3, target: Vector3) -> void:
	level.get_node("CanvasLayer").visible = false
	for c in level.get_children():
		if c is CanvasLayer: c.visible = false
	cam.make_current()
	cam.look_at_from_position(eye, target)
func _player_cam() -> void:
	for c in level.get_children():
		if c is CanvasLayer: c.visible = true
	level.get_node("CanvasLayer").get_node("MainMenu").visible = false
	me.camera.make_current()
## Takes a bot out of the game for a photo: frozen, brain off.
func _hold(b: Node, pos: Vector3, yaw: float) -> void:
	var brain = b.get_node_or_null("BotBrain")
	if brain: brain.process_mode = Node.PROCESS_MODE_DISABLED
	b.frozen = true
	b.bot_move = Vector2.ZERO
	b.global_position = pos
	b.velocity = Vector3.ZERO
	b.rotation.y = yaw
func _ready():
	get_window().size = Vector2i(1600, 900)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://_probe_delete_me/thesis"))
	level = load(LevelScenes.for_mode("team_vs_team")).instantiate()
	level.start_config = {"host": true, "mode": "team_vs_team", "sub_mode": "Capture the Point", "class": 1, "team": 0, "bots": 7, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Mantas"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(6.0)
	gm = level.game_mode
	me = level.get_node("1")
	cam = Camera3D.new()
	level.add_child(cam)
	cam.fov = 70
	gm._start_match()
	me.frozen = true
	var reds := []
	for b in level.get_bots():
		if b.team == 0: reds.append(b)
	# 1. Capture point being fought over (wait until a few players are on it).
	_aim(Vector3(-8.5, 1.7, -8.5), Vector3(0, 0.6, 0))
	for k in 60:
		await _wait(0.5)
		me.health = me.max_health
		var on := 0
		for p in level._players():
			if p != me and Vector2(p.global_position.x, p.global_position.z).length() < 7.0: on += 1
		if on >= 3 and k > 10: break
	_aim(Vector3(-8.5, 1.7, -8.5), Vector3(0, 0.6, 0))
	await _wait(0.4)
	_save("tvt_ctp_game")
	# 2. Scoreboard (Tab).
	Input.action_press("scoreboard")
	await _wait(0.5)
	_save("tvt_scoreboard")
	Input.action_release("scoreboard")
	# 3. Medic looking at a hurt teammate.
	var mate = reds[0]
	_hold(mate, Vector3(-4.0, 0.05, -61.0), PI * 0.5)
	mate.health = 55
	mate.health_changed.emit(mate.health)
	_aim(Vector3(1.5, 1.7, -61.0), Vector3(-4.0, 1.2, -61.0))
	await _wait(0.8)
	_save("tvt_medic_card")
	# 4./5. Team door, closed and then opened by a teammate.
	_hold(mate, Vector3(-8.0, 0.05, -40.0), 0.0)
	me.global_position = Vector3(30, 0.1, 30)
	_free_cam(Vector3(0.3, 1.8, -57.5), Vector3(0, 1.9, -64.25))
	await _wait(1.2)
	_save("tvt_door_closed")
	_hold(mate, Vector3(0.0, 0.05, -66.0), 0.0)
	await _wait(1.2)
	_save("tvt_door_open")
	# 6. Capture point marking from above.
	_free_cam(Vector3(9.0, 6.5, 9.0), Vector3(0, 0, 0))
	await _wait(0.8)
	_save("tvt_capture_point")
	# 7. Pickups next to each other.
	var want := {"pills": Vector3(-1.2, 0, -40.6), "ammo_large": Vector3(0, 0, -40), "ammo_small": Vector3(1.2, 0, -40.6)}
	for c in gm.get_children():
		if !c.name.begins_with("Pickup"): continue
		for key in want:
			if want[key] != null and str(c.scene_file_path).contains(key):
				c.global_position = want[key]
				c.set("available", true)
				if c.has_method("_set_available"): c._set_available(true)
				want[key] = null
	_free_cam(Vector3(0, 1.3, -37.2), Vector3(0, 0.25, -40.3))
	await _wait(0.8)
	_save("tvt_pickups")
	# 8. Hidden cigarette pack.
	var best = null
	for c in gm.get_children():
		if c.name.begins_with("Pickup") and str(c.scene_file_path).contains("cigarettes"):
			if best == null or c.global_position.distance_to(Vector3(-21, 5, 0)) < best.global_position.distance_to(Vector3(-21, 5, 0)): best = c
	if best:
		best._set_available(true)
		var bp: Vector3 = best.global_position
		_free_cam(bp + Vector3(2.2, 1.4, 1.6), bp + Vector3(0, 0.15, 0))
		await _wait(0.8)
		_save("tvt_cigarette_hidden")
	# 9. A smoking player (seen from the front).
	var smoker = reds[1] if reds.size() > 1 else mate
	_hold(smoker, Vector3(-6.0, 0.05, -48.0), 0.0)
	smoker.receive_cigarettes()
	await _wait(2.5)
	var sp: Vector3 = smoker.global_position
	_free_cam(sp + Vector3(0.7, 1.75, -1.7), sp + Vector3(0, 1.45, 0))
	await _wait(0.6)
	_save("tvt_smoking")
	get_tree().quit()

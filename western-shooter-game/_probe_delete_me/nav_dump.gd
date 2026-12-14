extends Node
# Throwaway: dumps the zombie navmesh of wave survival. Safe to delete.
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
func _wait(t: float) -> void:
	await get_tree().create_timer(t).timeout
func _ready():
	var level = load(LevelScenes.for_mode("wave_survival")).instantiate()
	level.start_config = {"host": true, "mode": "wave_survival", "sub_mode": "", "class": 1, "team": 0, "bots": 0, "host_port": 9995, "upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await _wait(0.2)
	get_tree().current_scene = level
	await _wait(6.0)
	level.game_mode.state_left = 9999.0
	var reg = level.get_node_or_null("ZombieNavigation")
	var nm: NavigationMesh = reg.navigation_mesh
	var doors := []
	for d in level.game_mode._doors:
		doors.append({"centre": [d.centre.x, d.centre.y, d.centre.z], "parts": d.parts.size(), "open": d.open})
	var markers := {}
	for holder in ["ComputerPoints", "SpawnPoints/Players", "PickupSpots"]:
		var h = level.get_node_or_null(holder)
		if h:
			for m in h.get_children(): markers[holder + "/" + m.name] = [m.global_position.x, m.global_position.y, m.global_position.z]
	for d in level.get_node("DeadEnds").get_children():
		markers["DeadEnds/" + d.name] = [d.global_position.x, d.global_position.y, d.global_position.z]
	var polys := []
	for i in nm.get_polygon_count():
		polys.append(Array(nm.get_polygon(i)))
	var verts := []
	for v in nm.get_vertices():
		verts.append([snappedf(v.x, 0.01), snappedf(v.y, 0.01), snappedf(v.z, 0.01)])
	var sp := []
	for m in level.get_node("EnemySpawns").get_children():
		sp.append([m.name, m.global_position.x, m.global_position.y, m.global_position.z])
	var f := FileAccess.open("res://_probe_delete_me/nav_dump.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"v": verts, "p": polys, "spawns": sp, "doors": doors, "markers": markers}))
	f.close()
	get_tree().quit()

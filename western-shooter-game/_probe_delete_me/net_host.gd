extends Node
# Throwaway measurement harness: a LISTEN SERVER (host plays too) that logs how much it sends.
# Started by net_orch.gd as its own game process. Safe to delete.
# Args (after "--"): --mode= --port= --bots= --out= --zombies=26 --quitflag=<path>
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var args := {}
var level
var rec := {"samples": [], "events": []}
var _t := 0.0
var _out := ""

func _now() -> float: return Time.get_unix_time_from_system()

func _save() -> void:
	var f := FileAccess.open(_out, FileAccess.WRITE)
	if f: f.store_string(JSON.stringify(rec)); f.close()

func _ready() -> void:
	get_window().size = Vector2i(640, 360)
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else "true"
	_out = ProjectSettings.globalize_path(str(args.get("out", "res://_probe_delete_me/net/host.json")))
	var mode := str(args.get("mode", "team_vs_team"))
	level = load(LevelScenes.for_mode(mode)).instantiate()
	level.start_config = {"host": true, "mode": mode, "sub_mode": "Capture the Point" if mode == "team_vs_team" else "",
		"class": 1, "team": 0, "bots": int(args.get("bots", "0")), "host_port": int(args.get("port", "9995")),
		"upnp": false, "bot_difficulty": 1, "name": "Host"}
	get_tree().root.add_child.call_deferred(level)
	await get_tree().create_timer(0.3).timeout
	get_tree().current_scene = level
	rec.events.append(["started", _now()])
	_save()

func _process(delta: float) -> void:
	if level == null or !is_instance_valid(level): return
	var peer = multiplayer.multiplayer_peer
	if !(peer is ENetMultiplayerPeer) or peer.host == null: return
	# Keep the local player alive and out of the way (zombies would otherwise kill it).
	var me = level.get_node_or_null("1")
	if me:
		me.frozen = true
		me.health = me.max_health
	var gm = level.get("game_mode")
	if gm and str(args.get("mode", "")) == "wave_survival":
		if gm.state == "intermission": gm._start_wave(8)
		# Fill up to N zombies at once so the load is known.
		var want := int(args.get("zombies", "26"))
		if gm.state == "wave" and gm._alive_count() < want and gm._to_spawn > 0:
			gm._to_spawn -= 1
			gm._spawn_zombie()
		for p in level._players(): p.health = p.max_health
	if gm and str(args.get("mode", "")) == "team_vs_team" and gm.phase != "playing":
		gm._start_match()
	var qf := str(args.get("quitflag", ""))
	if qf != "" and FileAccess.file_exists(qf):
		rec.events.append(["quit", _now()])
		_save()
		DirAccess.remove_absolute(qf)
		get_tree().quit()
		return
	_t += delta
	if _t >= 1.0:
		var sent: int = peer.host.pop_statistic(ENetConnection.HOST_TOTAL_SENT_DATA)
		var pk: int = peer.host.pop_statistic(ENetConnection.HOST_TOTAL_SENT_PACKETS)
		var recv: int = peer.host.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_DATA)
		var zombies := 0
		if gm and gm.get("_zombies") != null: zombies = gm._zombies.size()
		rec.samples.append({"t": _now(), "dt": _t, "sent": sent, "packets": pk, "recv": recv,
			"peers": multiplayer.get_peers().size(), "players": level._players().size(), "zombies": zombies})
		_t = 0.0
		_save()

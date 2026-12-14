extends Node
# Throwaway measurement harness: a CLIENT that joins (directly or through the orchestrator's
# delay/loss relay) and logs round-trip time, received data and how often other players' positions
# update. Also notices host migration (server gone -> this game becomes the host). Safe to delete.
# Args: --mode= --port= --out= --name=
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")
var args := {}
var rec := {"samples": [], "events": [], "gaps": []}
var _out := ""
var _t := 0.0
var _last_pos := {}      # node instance id -> [pos, time of last change]
var _changes := 0
var _changed := {}     # players that moved this second
var _disc_at := -1.0
var _hosted := false
var _joined_at := -1.0

func _now() -> float: return Time.get_unix_time_from_system()

func _save() -> void:
	var f := FileAccess.open(_out, FileAccess.WRITE)
	if f: f.store_string(JSON.stringify(rec)); f.close()

func _ready() -> void:
	get_window().size = Vector2i(640, 360)
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else "true"
	_out = ProjectSettings.globalize_path(str(args.get("out", "res://_probe_delete_me/net/client.json")))
	var mode := str(args.get("mode", "team_vs_team"))
	var level = load(LevelScenes.for_mode(mode)).instantiate()
	level.start_config = {"host": false, "mode": mode, "address": "127.0.0.1", "port": int(args.get("port", "9995")),
		"class": 1, "team": 1, "name": str(args.get("name", "Client"))}
	get_tree().root.add_child.call_deferred(level)
	multiplayer.server_disconnected.connect(func():
		_disc_at = _now()
		rec.events.append(["server_disconnected", _disc_at]); _save())
	multiplayer.connected_to_server.connect(func():
		rec.events.append(["connected", _now()]); _save())
	rec.events.append(["started", _now()])
	_save()

func _level():
	return get_tree().root.get_node_or_null("Level")

func _physics_process(_delta: float) -> void:
	var level = _level()
	if level == null: return
	var mp := multiplayer
	# Host migration: the server went away and this game is now the server with a running mode.
	if _disc_at > 0.0 and !_hosted and mp.multiplayer_peer is ENetMultiplayerPeer and mp.is_server() \
			and level.get("game_mode") != null and level.get_node_or_null(str(mp.get_unique_id())) != null:
		_hosted = true
		rec.events.append(["now_host", _now()])
		_save()
	if mp.multiplayer_peer == null or !(mp.multiplayer_peer is ENetMultiplayerPeer) or mp.is_server(): return
	if mp.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED: return
	# Count position updates of other players (each change = one update arrived).
	var now := Time.get_ticks_msec() / 1000.0
	var my_id := mp.get_unique_id()
	for p in level._players():
		if p.name == str(my_id): continue
		var key: int = p.get_instance_id()
		var pos: Vector3 = p.global_position
		if _last_pos.has(key):
			if pos.distance_squared_to(_last_pos[key][0]) > 1e-8:
				_changes += 1
				_changed[key] = true
				var gap: float = now - _last_pos[key][1]
				if gap < 1.0: rec.gaps.append(snappedf(gap * 1000.0, 0.1))
				_last_pos[key] = [pos, now]
		else:
			_last_pos[key] = [pos, now]

func _process(delta: float) -> void:
	_t += delta
	if _t < 1.0: return
	var mp := multiplayer
	var s := {"t": _now(), "dt": _t, "connected": false}
	if mp.multiplayer_peer is ENetMultiplayerPeer and !mp.is_server() \
			and mp.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED:
		var ep: ENetMultiplayerPeer = mp.multiplayer_peer
		var sp: ENetPacketPeer = ep.get_peer(1)
		s.connected = true
		if sp:
			s.rtt = sp.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME)
			s.rtt_var = sp.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME_VARIANCE)
			s.loss = sp.get_statistic(ENetPacketPeer.PEER_PACKET_LOSS) / float(ENetPacketPeer.PACKET_LOSS_SCALE)
		s.recv = ep.host.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_DATA)
		s.sent = ep.host.pop_statistic(ENetConnection.HOST_TOTAL_SENT_DATA)
		var level = _level()
		s.remote_players = level._players().size() - 1 if level else 0
		s.updates = _changes
		s.moving = _changed.size()
	_changes = 0
	_changed.clear()
	_t = 0.0
	rec.samples.append(s)
	if rec.gaps.size() > 20000: rec.gaps = rec.gaps.slice(-20000)
	_save()

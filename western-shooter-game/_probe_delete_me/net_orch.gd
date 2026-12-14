extends Node
# Throwaway measurement harness (run this scene). Starts host and client games as separate
# processes, optionally puts a delay/packet-loss relay between them, triggers host migration,
# and pings the real dedicated servers through the master server. Raw logs go to
# res://_probe_delete_me/net/. Safe to delete.
const Browser = preload("res://Scripts/Network/server_browser_service.gd")
const NetConfig = preload("res://Scripts/Network/net_config.gd")
const RELAY_PORT := 9850
var exe := OS.get_executable_path()
var proj := ProjectSettings.globalize_path("res://").trim_suffix("/")
var outdir := ProjectSettings.globalize_path("res://_probe_delete_me/net")
var orch := {"sessions": [], "ping": [], "notes": []}
var _pids: Array = []
# relay (runs in its own thread for ms accuracy)
var _relay_thread: Thread
var _relay_run := false
var _relay_cfg := {}
var _relay_stats := {}
var _mutex := Mutex.new()

func _now() -> float: return Time.get_unix_time_from_system()
func _wait(t: float) -> void: await get_tree().create_timer(t).timeout
func _save() -> void:
	var f := FileAccess.open(outdir + "/orch.json", FileAccess.WRITE)
	if f: f.store_string(JSON.stringify(orch, " ")); f.close()

func _spawn(scene: String, uargs: Array) -> int:
	var a := ["--path", proj, "--resolution", "640x360", scene, "--"] + uargs
	var pid := OS.create_process(exe, a)
	_pids.append(pid)
	return pid

func _kill_all() -> void:
	for pid in _pids:
		if OS.is_process_running(pid): OS.kill(pid)
	_pids.clear()

# --- relay -----------------------------------------------------------------------------------
func _relay_loop() -> void:
	var cfg: Dictionary = _relay_cfg
	var inb := PacketPeerUDP.new()
	inb.bind(RELAY_PORT, "127.0.0.1")
	var outb := PacketPeerUDP.new()
	outb.bind(RELAY_PORT + 1, "127.0.0.1")
	outb.set_dest_address("127.0.0.1", int(cfg.host_port))
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var delay_us := int(float(cfg.delay_ms) * 1000.0)
	var jit_us := int(float(cfg.get("jitter_ms", 0.0)) * 1000.0)
	var loss := float(cfg.loss)
	var cip := ""
	var cport := 0
	var q := []
	var n_c2s := 0; var n_s2c := 0; var d_c2s := 0; var d_s2c := 0
	while true:
		_mutex.lock()
		var run := _relay_run
		_mutex.unlock()
		if !run: break
		while inb.get_available_packet_count() > 0:
			var d := inb.get_packet()
			cip = inb.get_packet_ip()
			cport = inb.get_packet_port()
			n_c2s += 1
			if rng.randf() < loss: d_c2s += 1; continue
			q.append([Time.get_ticks_usec() + delay_us + (rng.randi_range(-jit_us, jit_us) if jit_us > 0 else 0), 0, d])
		while outb.get_available_packet_count() > 0:
			var d2 := outb.get_packet()
			n_s2c += 1
			if rng.randf() < loss: d_s2c += 1; continue
			q.append([Time.get_ticks_usec() + delay_us + (rng.randi_range(-jit_us, jit_us) if jit_us > 0 else 0), 1, d2])
		var now := Time.get_ticks_usec()
		var keep := []
		for e in q:
			if e[0] <= now:
				if e[1] == 0: outb.put_packet(e[2])
				elif cport != 0:
					inb.set_dest_address(cip, cport)
					inb.put_packet(e[2])
			else: keep.append(e)
		q = keep
		OS.delay_usec(250)
	inb.close(); outb.close()
	_mutex.lock()
	_relay_stats = {"c2s": n_c2s, "s2c": n_s2c, "dropped_c2s": d_c2s, "dropped_s2c": d_s2c}
	_mutex.unlock()

func _relay_start(cfg: Dictionary) -> void:
	_relay_cfg = cfg
	_relay_run = true
	_relay_thread = Thread.new()
	_relay_thread.start(_relay_loop)

func _relay_stop() -> Dictionary:
	if _relay_thread == null: return {}
	_mutex.lock(); _relay_run = false; _mutex.unlock()
	_relay_thread.wait_to_finish()
	_relay_thread = null
	return _relay_stats.duplicate()

# --- one session -------------------------------------------------------------------------------
func _session(sname: String, mode: String, bots: int, port: int, duration: float, relay = null, migration := "") -> void:
	var s := {"name": sname, "mode": mode, "bots": bots, "port": port, "relay": relay, "migration": migration}
	var host_out := "%s/%s_host.json" % [outdir, sname]
	var client_out := "%s/%s_client.json" % [outdir, sname]
	var qflag := "%s/%s_quit.flag" % [outdir, sname]
	for f in [host_out, client_out, qflag]:
		if FileAccess.file_exists(f): DirAccess.remove_absolute(f)
	var host_pid := _spawn("res://_probe_delete_me/net_host.tscn", ["--mode=%s" % mode, "--port=%d" % port, "--bots=%d" % bots,
		"--out=%s" % host_out, "--quitflag=%s" % qflag, "--zombies=26"])
	s.host_started = _now()
	await _wait(8.0)
	var cport := port
	if relay != null:
		var cfg: Dictionary = relay.duplicate()
		cfg.host_port = port
		_relay_start(cfg)
		cport = RELAY_PORT
	_spawn("res://_probe_delete_me/net_client.tscn", ["--mode=%s" % mode, "--port=%d" % cport, "--out=%s" % client_out, "--name=Client"])
	s.client_started = _now()
	if migration == "":
		await _wait(duration)
	else:
		await _wait(15.0)
		s.trigger_at = _now()
		if migration == "quit":
			var f := FileAccess.open(qflag, FileAccess.WRITE)
			f.store_string("quit"); f.close()
		else:
			OS.kill(host_pid)
		await _wait(16.0)
	s.ended = _now()
	if relay != null: s.relay_stats = _relay_stop()
	_kill_all()
	orch.sessions.append(s)
	_save()
	await _wait(2.5)

# --- ping to the real dedicated servers --------------------------------------------------------
func _ping_test() -> void:
	var b = Browser.new()
	add_child(b)
	await _wait(0.2)
	orch.master_url = b.master_url
	for i in 6:
		b.refresh()
		await _wait(3.5)
		var row := {"t": _now(), "master_status": b.master_status, "servers": []}
		for id in b.servers:
			var sv: Dictionary = b.servers[id]
			row.servers.append({"name": sv.get("name", ""), "mode": sv.get("mode", ""), "address": sv.get("address", ""),
				"port": sv.get("port", 0), "ping": sv.get("ping", -1), "source": sv.get("source", ""), "dedicated": sv.get("dedicated", false)})
		orch.ping.append(row)
		_save()
	b.queue_free()

func _ready() -> void:
	get_window().size = Vector2i(480, 270)
	DirAccess.make_dir_recursive_absolute(outdir)
	orch.started = _now()
	orch.exe = exe
	_save()
	await _ping_test()
	await _session("tvt_direct", "team_vs_team", 7, 9991, 25.0)
	await _session("ws_direct", "wave_survival", 0, 9992, 30.0)
	await _session("tvt_d25", "team_vs_team", 7, 9993, 20.0, {"delay_ms": 25, "loss": 0.0})
	await _session("tvt_d50_l1", "team_vs_team", 7, 9994, 20.0, {"delay_ms": 50, "loss": 0.01})
	await _session("tvt_d100_l2", "team_vs_team", 7, 9995, 20.0, {"delay_ms": 100, "loss": 0.02})
	await _session("tvt_d150_l5", "team_vs_team", 7, 9996, 20.0, {"delay_ms": 150, "jitter_ms": 10, "loss": 0.05})
	for i in 3:
		await _session("mig_quit_%d" % i, "team_vs_team", 3, 9997 + i, 0.0, null, "quit")
	for i in 3:
		await _session("mig_kill_%d" % i, "team_vs_team", 3, 10001 + i, 0.0, null, "kill")
	orch.finished = _now()
	_save()
	get_tree().quit()

func _exit_tree() -> void:
	_relay_stop()
	_kill_all()

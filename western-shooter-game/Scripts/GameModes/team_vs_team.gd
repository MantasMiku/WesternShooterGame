extends "res://Scripts/GameModes/team_basic.gd"
## Team vs Team - Capture the Point ("king of the hill").
##
## HOW A MATCH WORKS
##  - The point (the level's Objectives/CapturePoint marker) starts neutral.
##  - Stand on it with only your team there to capture it (CAPTURE_SECONDS, faster with more
##    teammates: 2 players = 1.5x, 3+ = 2x). If both teams stand on it, it's CONTESTED and nothing moves.
##  - While your team owns the point, your team's clock counts down from HOLD_SECONDS (2:30).
##    The enemy has to take the point back to stop it. First team whose clock reaches 0:00 wins.
##  - OVERTIME: if your clock runs out while the enemy is on the point (or has capture progress),
##    the match keeps going until they're pushed off.
##  - Safety net: after MATCH_LIMIT the team with less time left on its clock wins.
##  - Pickups (health/ammo) come from team_basic.gd.
##
## Phases (like Death Match): waiting (needs a player on each team) -> countdown -> playing -> results -> countdown...
##
## WHO RUNS WHAT
##  The server decides everything (capture progress, clocks, kills, phases) and sends it to the
##  clients: the point state 10x a second (_sync_point, unreliable - a lost update is replaced by
##  the next one) and phase/score changes reliably. Clients only draw it: the HUD
##  (Scenes/UI/team_vs_team_hud.gd) and the coloured circle + flag on the point (built below).
##  Created by the level (_ensure_game_mode) on every peer, named "GameMode".

const HUD_SCRIPT := preload("res://Scenes/UI/team_vs_team_hud.gd")

const HOLD_SECONDS := 150.0       ## Each team must own the point this long in total to win (2:30).
const CAPTURE_SECONDS := 8.0      ## Time for ONE player to capture the point.
const MATCH_LIMIT := 900.0        ## 15 min safety limit, then the team closer to winning wins.
const RESULTS_SECONDS := 10.0
const COUNTDOWN_FIRST := 15.0     ## Warm-up before the first match.
const COUNTDOWN_NEXT := 6.0       ## Countdown after the results screen.
const POINT_RADIUS := 7.0         ## Metres from the marker (flat distance) that count as "on the point".
const POINT_HEIGHT := 4.0         ## ...and at most this far above/below it.
const TEAM_NAMES := ["RED", "BLUE"]
const TEAM_COLORS := [Color(0.95, 0.3, 0.25), Color(0.3, 0.55, 1.0)]
const NEUTRAL_COLOR := Color(0.55, 0.5, 0.42)   ## Dusty tan while nobody owns the point (on the map).
const NEUTRAL_UI_COLOR := Color(0.9, 0.88, 0.8) ## The same "nobody" in the HUD, lighter so it reads on screen.
const FILL_ALPHA := 0.16          ## How see-through the capture area tint is.
const PROGRESS_ALPHA := 0.35      ## The growing capture-progress disc.

var time_left := 0.0              ## Countdown / results timer, or match time left while playing.
var stats := {}                   ## peer id -> {name, class, team, kills, assists, deaths, damage, caps}
var winner := -1                  ## Winning team (0 red, 1 blue), -1 = none / draw.
var hud: Control
var local_player: Node

# Point state (decided by the server, copied to clients by _sync_point).
var owner_team := -1              ## Team that owns the point, -1 = neutral.
var cap_team := -1                ## Team currently capturing, -1 = none.
var cap_progress := 0.0           ## 0..1 capture progress of cap_team.
var contested := false            ## Both teams on the point.
var hold_left := [HOLD_SECONDS, HOLD_SECONDS]   ## Each team's clock.
var overtime := false
var on_point := [0, 0]            ## Living players of each team on the point (for the HUD).
var team_kills := [0, 0]

var point_pos := Vector3.ZERO     ## Where the point is (from the CapturePoint marker).
var _sync_left := 0.0             # server: next state sync
var _point_sync_left := 0.0       # server: next point sync
var _stats_dirty := false         # server: damage changed since the last scoreboard sync
# Visuals on the point (every peer).
var _disc_mat: StandardMaterial3D
var _ring_mat: StandardMaterial3D
var _progress_disc: MeshInstance3D
var _progress_mat: StandardMaterial3D
var _flag_mat: StandardMaterial3D


## Everyone: pickups (super), the point visuals and the HUD.
func _ready() -> void:
	super()
	phase = "waiting"
	var marker := level.get_node_or_null("Objectives/CapturePoint")
	if marker is Node3D: point_pos = marker.global_position
	_build_point_visuals()
	if !level.is_dedicated_server:
		hud = HUD_SCRIPT.new()
		hud.game_mode = self
		var layer: CanvasLayer = level.get_node("CanvasLayer")
		layer.add_child(hud)
		layer.move_child(hud, level.pause_menu.get_index())   # under the pause menu


# --- Players ---------------------------------------------------------------------------------

## Server: someone joined (or switched class). Adds/updates their scoreboard line.
func register_player(id: int, player_name: String, class_name_text: String) -> void:
	super(id, player_name, class_name_text)   # pickup sync for late joiners
	if !multiplayer.is_server(): return
	var p = level.get_node_or_null(str(id))
	var team: int = p.team if p else 0
	if stats.has(id):
		stats[id].name = player_name
		stats[id]["class"] = class_name_text
		stats[id].team = team
	else:
		# Back after a host migration? Then they get their old line back (on their current team).
		var restored = level.take_migrated_stats(id) if level.has_method("take_migrated_stats") else null
		if restored is Dictionary:
			stats[id] = restored
			stats[id].name = player_name
			stats[id]["class"] = class_name_text
			stats[id].team = team
		else:
			stats[id] = {"name": player_name, "class": class_name_text, "team": team, "kills": 0, "assists": 0, "deaths": 0, "damage": 0, "caps": 0}
	_sync_stats.rpc(stats, team_kills)
	_sync_state.rpc(phase, time_left, winner)
	_send_point()


func unregister_player(id: int) -> void:
	if !multiplayer.is_server(): return
	stats.erase(id)
	_sync_stats.rpc(stats, team_kills)


## Host migration: the match state a new host needs (the scoreboard is copied by the level).
func migration_state() -> Dictionary:
	return {"phase": phase, "time_left": time_left, "winner": winner, "owner_team": owner_team,
		"cap_team": cap_team, "cap_progress": cap_progress, "hold_left": hold_left.duplicate(),
		"overtime": overtime, "team_kills": team_kills.duplicate()}


## Host migration: the new host carries on from the old host's state (clocks, point, kills).
func restore_migration(d: Dictionary) -> void:
	phase = str(d.get("phase", phase))
	time_left = float(d.get("time_left", time_left))
	winner = int(d.get("winner", -1))
	owner_team = int(d.get("owner_team", -1))
	cap_team = int(d.get("cap_team", -1))
	cap_progress = float(d.get("cap_progress", 0.0))
	var hl: Array = d.get("hold_left", [HOLD_SECONDS, HOLD_SECONDS])
	hold_left = [float(hl[0]), float(hl[1])]
	overtime = bool(d.get("overtime", false))
	var tk: Array = d.get("team_kills", [0, 0])
	team_kills = [int(tk[0]), int(tk[1])]
	_update_point_visuals()


## Our own player (on this peer): HUD + report our deaths to the server.
func bind_local_player(p: Node) -> void:
	local_player = p
	if hud: hud.local_player = p
	p.died.connect(_on_local_player_died)
	p.frozen = phase == "results"


func _on_local_player_died(killer_id: int) -> void:
	if hud: hud.show_death(stats[killer_id].name if stats.has(killer_id) else "", local_player.died_from_fall)
	report_death.rpc_id(1, killer_id, local_player.get_assisters(killer_id))


## Client -> server: "I died, this is who killed me". The server uses the real sender id.
@rpc("any_peer", "call_local", "reliable")
func report_death(killer_id: int, assisters: Array = []) -> void:
	if !multiplayer.is_server(): return
	var victim := multiplayer.get_remote_sender_id()
	if victim == 0: victim = multiplayer.get_unique_id()   # the host's own player
	process_death(victim, killer_id, assisters)


## Victim's peer -> server: `attacker_id` took `amount` health off someone (scoreboard damage).
## Counted only during a match; the scoreboard is re-sent at most once a second.
@rpc("any_peer", "call_local", "reliable")
func report_damage(attacker_id: int, amount: int) -> void:
	if !multiplayer.is_server() or phase != "playing" or !stats.has(attacker_id) or amount <= 0: return
	stats[attacker_id].damage += amount
	_stats_dirty = true


## Server: count a death (bots are reported directly by the level).
func process_death(victim: int, killer_id: int, assisters: Array = []) -> void:
	if phase != "playing" or !stats.has(victim): return
	var v: Dictionary = stats[victim]
	v.deaths += 1
	var killer_name := ""
	var killer_team := -1
	if stats.has(killer_id) and killer_id != victim:
		var k: Dictionary = stats[killer_id]
		k.kills += 1
		killer_name = k.name
		killer_team = k.team
		if killer_team in [0, 1]: team_kills[killer_team] += 1
	# Assists: others who hurt the victim in the last 10 s.
	var assist_names := PackedStringArray()
	for a in assisters:
		if a == victim or a == killer_id or !stats.has(a): continue
		stats[a].assists += 1
		assist_names.append(stats[a].name)
	_sync_stats.rpc(stats, team_kills)
	_kill_feed.rpc(killer_name, killer_team, v.name, v.team, " + ".join(assist_names))


# --- Server: match flow ---------------------------------------------------------------------

## Both teams need at least one player (people or bots) before a match can start.
func _teams_ready() -> bool:
	var has := [false, false]
	for s in stats.values():
		if s.team in [0, 1]: has[s.team] = true
	return has[0] and has[1]


func _process(delta: float) -> void:
	if multiplayer.multiplayer_peer == null: return
	_tick_cigarettes(delta)   # hidden cigarette pack event (team_basic.gd)
	if !multiplayer.is_server():
		time_left = maxf(time_left - delta, 0.0)   # smooth between server updates
		return
	match phase:
		"waiting":
			if _teams_ready(): _start_countdown(COUNTDOWN_FIRST)
		"countdown":
			time_left -= delta
			if !_teams_ready():
				phase = "waiting"
				_sync_state.rpc(phase, 0.0, winner)
			elif time_left <= 0.0:
				_start_match()
		"results":
			time_left -= delta
			if time_left <= 0.0:
				if _teams_ready(): _start_countdown(COUNTDOWN_NEXT)
				else:
					phase = "waiting"
					_sync_state.rpc(phase, 0.0, winner)
					_unfreeze_all.rpc()
					for b in level.get_bots(): b.frozen = false
	_sync_left -= delta
	if _sync_left <= 0.0:
		_sync_left = 1.0
		_sync_state.rpc(phase, maxf(time_left, 0.0), winner)
		if _stats_dirty:
			_stats_dirty = false
			_sync_stats.rpc(stats, team_kills)


## Server, every physics frame: the capture logic (player positions are physics data).
func _physics_process(delta: float) -> void:
	if multiplayer.multiplayer_peer == null or !multiplayer.is_server() or phase != "playing": return
	time_left -= delta
	# Who is standing on the point?
	on_point = [0, 0]
	for p in level._players():
		if p.is_dead or !(p.team in [0, 1]): continue
		var d: Vector3 = p.global_position - point_pos
		if Vector2(d.x, d.z).length() <= POINT_RADIUS and absf(d.y) <= POINT_HEIGHT:
			on_point[p.team] += 1
	contested = on_point[0] > 0 and on_point[1] > 0
	if !contested:
		var team_on := 0 if on_point[0] > 0 else (1 if on_point[1] > 0 else -1)
		if team_on == -1 or team_on == owner_team:
			# Nobody there, or only the owners: any enemy progress slowly drains away
			# (faster when the owners stand on it).
			var drain := (1.0 if team_on == owner_team and team_on != -1 else 0.5) / CAPTURE_SECONDS
			cap_progress = maxf(cap_progress - drain * delta, 0.0)
			if cap_progress <= 0.0: cap_team = -1
		else:
			# Only one non-owning team on it: capture. 1 player = 1x, 2 = 1.5x, 3+ = 2x.
			var rate := (1.0 + 0.5 * (mini(on_point[team_on], 3) - 1)) / CAPTURE_SECONDS
			if cap_team != team_on and cap_progress > 0.0:
				# The other team had progress: wipe theirs first.
				cap_progress -= rate * delta
				if cap_progress <= 0.0:
					cap_progress = 0.0
					cap_team = team_on
			else:
				cap_team = team_on
				cap_progress += rate * delta
				if cap_progress >= 1.0: _captured(team_on)
	# The owners' clock runs while they hold the point.
	overtime = false
	if owner_team in [0, 1]:
		hold_left[owner_team] = maxf(hold_left[owner_team] - delta, 0.0)
		if hold_left[owner_team] <= 0.0:
			var enemy := 1 - owner_team
			# Overtime: the enemy is on the point or still has capture progress.
			if on_point[enemy] > 0 or (cap_team == enemy and cap_progress > 0.0):
				overtime = true
			else:
				_end_match(owner_team)
				return
	if time_left <= 0.0:
		# Time limit: the team closer to its goal wins (equal = draw).
		var w := -1
		if hold_left[0] < hold_left[1]: w = 0
		elif hold_left[1] < hold_left[0]: w = 1
		_end_match(w)
		return
	_point_sync_left -= delta
	if _point_sync_left <= 0.0:
		_point_sync_left = 0.1
		_send_point()


## Server: `team` took the point.
func _captured(team: int) -> void:
	owner_team = team
	cap_team = -1
	cap_progress = 0.0
	# Everyone of that team standing on the point gets a capture on the scoreboard.
	for p in level._players():
		if p.is_dead or p.team != team: continue
		var d: Vector3 = p.global_position - point_pos
		if Vector2(d.x, d.z).length() <= POINT_RADIUS and absf(d.y) <= POINT_HEIGHT:
			var id := int(str(p.name))
			if stats.has(id): stats[id].caps += 1
	_sync_stats.rpc(stats, team_kills)
	_send_point()
	_point_captured.rpc(team)


func _start_countdown(seconds: float) -> void:
	phase = "countdown"
	time_left = seconds
	_reset_point()
	_sync_state.rpc(phase, time_left, winner)
	_countdown_started.rpc(seconds)
	for b in level.get_bots(): b.frozen = false


func _start_match() -> void:
	for s in stats.values():
		for k in ["kills", "assists", "deaths", "damage", "caps"]: s[k] = 0
	team_kills = [0, 0]
	_reset_point()
	winner = -1
	phase = "playing"
	time_left = MATCH_LIMIT
	_sync_stats.rpc(stats, team_kills)
	_sync_state.rpc(phase, time_left, winner)
	_match_started.rpc()
	for b in level.get_bots():
		b.frozen = false
		b.respawn()


func _end_match(winning_team: int) -> void:
	phase = "results"
	winner = winning_team
	time_left = RESULTS_SECONDS
	_send_point()
	_sync_stats.rpc(stats, team_kills)
	_sync_state.rpc(phase, time_left, winner)
	_match_ended.rpc(winning_team)
	for b in level.get_bots(): b.frozen = true


func _reset_point() -> void:
	owner_team = -1
	cap_team = -1
	cap_progress = 0.0
	contested = false
	overtime = false
	hold_left = [HOLD_SECONDS, HOLD_SECONDS]
	on_point = [0, 0]
	_send_point()


func _send_point() -> void:
	if multiplayer.is_server():
		_sync_point.rpc(owner_team, cap_team, cap_progress, contested, hold_left[0], hold_left[1], overtime, on_point[0], on_point[1])


## Bots (bot_brain.gd): where to go when there's nothing better to do - a random spot on the
## point, so they fight over it. Returns null outside a match.
func bot_goal(_bot: Node):
	if phase != "playing" and phase != "countdown": return null
	var a := randf() * TAU
	var r := randf() * POINT_RADIUS * 0.6
	return point_pos + Vector3(cos(a) * r, 0.0, sin(a) * r)


# --- Everyone: updates from the server -------------------------------------------------------

@rpc("authority", "call_local", "unreliable_ordered")
func _sync_point(p_owner: int, p_cap_team: int, p_progress: float, p_contested: bool,
		red_left: float, blue_left: float, p_overtime: bool, red_on: int, blue_on: int) -> void:
	owner_team = p_owner
	cap_team = p_cap_team
	cap_progress = p_progress
	contested = p_contested
	hold_left = [red_left, blue_left]
	overtime = p_overtime
	on_point = [red_on, blue_on]
	_update_point_visuals()


@rpc("authority", "call_local", "reliable")
func _sync_stats(new_stats: Dictionary, new_team_kills: Array) -> void:
	stats = new_stats
	team_kills = new_team_kills
	if hud: hud.refresh()


@rpc("authority", "call_local", "reliable")
func _sync_state(new_phase: String, new_time_left: float, new_winner: int) -> void:
	phase = new_phase
	time_left = new_time_left
	winner = new_winner
	if local_player and is_instance_valid(local_player): local_player.frozen = phase == "results"


@rpc("authority", "call_local", "reliable")
func _countdown_started(seconds: float) -> void:
	if local_player and is_instance_valid(local_player): local_player.frozen = false
	if hud: hud.show_banner("GET READY", "Capture the point in %d seconds - hold it for %d:%02d to win." % [int(seconds), int(HOLD_SECONDS / 60.0), int(HOLD_SECONDS) % 60])


@rpc("authority", "call_local", "reliable")
func _match_started() -> void:
	winner = -1
	if local_player and is_instance_valid(local_player):
		local_player.frozen = false
		local_player.respawn()
	if hud: hud.show_banner("FIGHT!", "Take the point and hold it.")


@rpc("authority", "call_local", "reliable")
func _match_ended(winning_team: int) -> void:
	winner = winning_team
	if local_player and is_instance_valid(local_player): local_player.frozen = true
	# The HUD shows the winner on the results scoreboard (no banner, it would sit behind it).


@rpc("authority", "call_local", "reliable")
func _unfreeze_all() -> void:
	if local_player and is_instance_valid(local_player): local_player.frozen = false


@rpc("authority", "call_local", "reliable")
func _point_captured(team: int) -> void:
	if hud: hud.show_banner("%s TOOK THE POINT" % TEAM_NAMES[team], "")


## Server: someone found the cigarette pack (team_basic.gd) - everyone gets a banner.
func _announce_cigarettes(who: String) -> void:
	_cigarettes_banner.rpc(who)


@rpc("authority", "call_local", "reliable")
func _cigarettes_banner(who: String) -> void:
	if hud: hud.show_banner("%s LIT UP" % who.to_upper(), "Faster and tougher for a while... then the crash")


@rpc("authority", "call_local", "reliable")
func _kill_feed(killer_name: String, killer_team: int, victim_name: String, victim_team: int, assist_names := "") -> void:
	if hud: hud.add_kill(killer_name, killer_team, victim_name, victim_team, assist_names)


# --- Point visuals (every peer) ----------------------------------------------------------------

## A see-through disc showing the capture area (owner's colour), an inner disc that grows with
## the capture progress (capturing team's colour) and a flag on a pole (owner's colour).
func _build_point_visuals() -> void:
	var root := Node3D.new()
	root.name = "PointVisuals"
	add_child(root)
	root.position = point_pos
	# The marker may sit above the floor: put the visuals on the ground right below it.
	# (Deferred: the map's collision must be in the physics world before the ray can hit it.)
	_ground_point_visuals.call_deferred(root)
	# Capture area: a faint, lit tint on the ground (so it isn't a glowing white disc)...
	var disc := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = POINT_RADIUS
	cyl.bottom_radius = POINT_RADIUS
	cyl.height = 0.02
	cyl.radial_segments = 48
	_disc_mat = _flat_mat(NEUTRAL_COLOR, FILL_ALPHA)
	cyl.material = _disc_mat
	disc.mesh = cyl
	disc.position.y = 0.02
	disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(disc)
	# ...with a thin ring on the edge that shows the owner's colour clearly.
	var ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = POINT_RADIUS - 0.12
	torus.outer_radius = POINT_RADIUS + 0.12
	torus.rings = 64
	torus.ring_segments = 6
	_ring_mat = _flat_mat(NEUTRAL_COLOR, 0.75)
	torus.material = _ring_mat
	ring.mesh = torus
	ring.scale = Vector3(1.0, 0.35, 1.0)   # flatten it so it lies on the ground
	ring.position.y = 0.03
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(ring)
	# Capture progress (scaled by progress)
	_progress_disc = MeshInstance3D.new()
	var pcyl := CylinderMesh.new()
	pcyl.top_radius = POINT_RADIUS
	pcyl.bottom_radius = POINT_RADIUS
	pcyl.height = 0.02
	pcyl.radial_segments = 48
	_progress_mat = _flat_mat(NEUTRAL_COLOR, PROGRESS_ALPHA)
	pcyl.material = _progress_mat
	_progress_disc.mesh = pcyl
	_progress_disc.position.y = 0.035
	_progress_disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_progress_disc.visible = false
	root.add_child(_progress_disc)
	# Flag pole + flag
	var pole := MeshInstance3D.new()
	var pole_mesh := CylinderMesh.new()
	pole_mesh.top_radius = 0.06
	pole_mesh.bottom_radius = 0.08
	pole_mesh.height = 7.0
	pole.mesh = pole_mesh
	pole.position.y = 3.5
	root.add_child(pole)
	var flag := MeshInstance3D.new()
	var flag_mesh := BoxMesh.new()
	flag_mesh.size = Vector3(1.8, 1.1, 0.05)
	_flag_mat = StandardMaterial3D.new()
	_flag_mat.albedo_color = NEUTRAL_COLOR
	_flag_mat.emission_enabled = true
	_flag_mat.emission = NEUTRAL_COLOR * 0.3
	flag_mesh.material = _flag_mat
	flag.mesh = flag_mesh
	flag.position = Vector3(0.95, 6.3, 0)
	root.add_child(flag)
	_update_point_visuals()


## See-through material that is still lit by the sun (shaded), so it sits in the scene
## instead of glowing; roughness 1 = no shiny highlight.
func _flat_mat(c: Color, alpha: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.roughness = 1.0
	m.albedo_color = Color(c, alpha)
	return m


## Moves the point visuals straight down onto the floor below the CapturePoint marker.
func _ground_point_visuals(root: Node3D) -> void:
	if !is_instance_valid(root) or !root.is_inside_tree(): return
	var from := point_pos + Vector3.UP * 0.5
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * 5.0, 1)   # layer 1 = world
	var hit := root.get_world_3d().direct_space_state.intersect_ray(q)
	if !hit.is_empty(): root.global_position = hit.position


func _update_point_visuals() -> void:
	if _disc_mat == null: return
	var c: Color = TEAM_COLORS[owner_team] if owner_team in [0, 1] else NEUTRAL_COLOR
	_disc_mat.albedo_color = Color(c, FILL_ALPHA)
	_ring_mat.albedo_color = Color(c, 0.75)
	_flag_mat.albedo_color = c
	_flag_mat.emission = c * 0.3
	_progress_disc.visible = cap_team in [0, 1] and cap_progress > 0.0
	if _progress_disc.visible:
		_progress_mat.albedo_color = Color(TEAM_COLORS[cap_team], PROGRESS_ALPHA)
		var s := maxf(cap_progress, 0.02)
		_progress_disc.scale = Vector3(s, 1.0, s)

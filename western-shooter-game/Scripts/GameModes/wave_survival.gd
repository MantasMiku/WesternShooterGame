extends "res://Scripts/GameModes/team_basic.gd"
## Wave Survival: everyone on one team against waves of zombies. Kill zombies for money, pool
## that money to open the doors to the rest of the map, and buy upgrades at the terminals.
##
## Extends team_basic.gd, so the health/ammo pickups from the PickupSpots markers still work.
##
## Flow (all decided by the SERVER, clients only display it):
##   intermission (countdown) -> wave N (zombies spawn until the wave's quota is used up)
##   -> all zombies dead = wave cleared (+bonus money, ammo refilled, dead players come back) -> intermission ...
##   Everybody dead during a wave = OVERRUN: short banner, then everything resets to wave 1.
##   Every 3rd wave some of the zombies are BOSSES (bigger, tougher, hit harder, worth 5x the money).
##
## Where zombies come from: only the dead ends of the newest area - between the last door you
## opened and the next locked one (DOORS lists which spawns belong to which door; the older areas
## go quiet) - and of those the ones CLOSEST to a living player, measured
## along the zombies' paths. Each new zombie picks a random living player for that, so players who
## split up all get zombies near them, and nobody waits for a zombie walking in from 150 m away.
##
## Dead players do NOT respawn during a wave - they come back at the next intermission.
##
## Networking (why not one MultiplayerSynchronizer per zombie?): there can be 60 zombies, and
## each synchronizer would send its own little packet. Instead the server packs ALL zombie
## positions into one message (_z_states, ~15 times a second, unreliable = a lost packet is just
## replaced by the next one). Spawns and deaths are rare one-off events, so they go reliable.
## Messages only go to peers that registered (have a player), so nobody gets an RPC for a
## GameMode node that doesn't exist on their side yet.
##
## Level nodes it reads (all optional, there are fallbacks):
##   EnemySpawns/*  - where zombies come from (Marker3D). See DOORS for which ones are behind a door.
##   FuncGodotMap/entity_N_func_moving_obj - the door panels (see DOORS)
##   ComputerPoints/* - an upgrade terminal stands on each marker (Scripts/World/upgrade_terminal.gd)

const RenderOptimizer = preload("res://Scripts/World/render_optimizer.gd")
const Zombie = preload("res://Scripts/Enemies/zombie.gd")
const UpgradeTerminal = preload("res://Scripts/World/upgrade_terminal.gd")
const UpgradeMenu = preload("res://Scripts/GameModes/wave_upgrade_menu.gd")
const WaveAbilities = preload("res://Scripts/GameModes/wave_abilities.gd")

const FIRST_INTERMISSION := 15.0
const INTERMISSION := 20.0
const OVERRUN_TIME := 7.0
## Spawn pacing. Seconds between spawns: SPAWN_INTERVAL on wave 1, a bit quicker each wave, never
## below SPAWN_INTERVAL_MIN (more players = a bit quicker too). And never more than
## MAX_ALIVE_BASE + MAX_ALIVE_PER_WAVE * wave zombies at once (+ MAX_ALIVE_PER_PLAYER per extra
## player), capped at MAX_ALIVE_CAP - so a wave comes as a steady stream, not a flood.
const SPAWN_INTERVAL := 2.2
const SPAWN_INTERVAL_MIN := 0.8
const SPAWN_INTERVAL_STEP := 0.12
const MAX_ALIVE_BASE := 6
const MAX_ALIVE_PER_WAVE := 2
const MAX_ALIVE_PER_PLAYER := 3
const MAX_ALIVE_CAP := 26
const BOT_PAY_CHECK := 0.5    ## Bots standing at a closed door put their money in (checked this often).
const STATE_SEND_INTERVAL := 1.0 / 15.0
const START_MONEY := 0
const INTERACT_RANGE := 2.6              ## How close (metres, sideways) you must be to a door to pay into it.

## Buyable doors. Every player can put money in until the price is paid, then the door opens for
## everyone. `parts` are the func_moving_obj entities of the map (FuncGodotMap children); "slide"
## parts move apart sideways by their own width, "up" parts rise by their own height.
## `spawns` = the EnemySpawns markers behind this door: they only send zombies once it's open
## (while EVERY spawn is still behind a closed door, all of them are used - the zombies walk
## through closed doors, so the start room is never safe).
const DOORS := [
	# Free (price 0 = open from the start): the start room has no spawns, so nothing would come in.
	# Door parts: "entity_N_func_moving_obj" = the Nth door entity in the map (see _door_part).
	{title = "DOOR", parts = ["entity_1_func_moving_obj", "entity_2_func_moving_obj"], price = 0, motion = "slide",
		spawns = ["DeadEndWest", "DeadEndNiche"]},
	{title = "DOOR", parts = ["entity_3_func_moving_obj"], price = 1500, motion = "up",
		spawns = ["DeadEndNorth", "DeadEndUpper", "DeadEndUpper2"]},
	# Up to the long upper corridor, the side ramps and the top floors (ComputerUpper is there).
	{title = "DOOR", parts = ["entity_4_func_moving_obj"], price = 2000, motion = "up",
		spawns = ["DeadEndUpper3", "DeadEndShortCut"]},   # ShortCut = the dead end in the shortcut door's room
	# The shortcut, and the west end of the upper corridor with the side room.
	{title = "SHORTCUT", parts = ["entity_5_func_moving_obj"], price = 1000, motion = "up",
		spawns = ["DeadEndUpper4", "DeadEndSideRoom"]},
	# The bridge corridor to the arena (and the two dead ends up the big room's side)...
	{title = "DOOR", parts = ["entity_6_func_moving_obj"], price = 2500, motion = "up",
		spawns = ["DeadEndUpper5", "DeadEndUpper6"]},
	# ...and the arena itself (a spawn in the hidden corner of each of its 8 side rooms).
	{title = "ARENA", parts = ["entity_7_func_moving_obj"], price = 3500, motion = "up",
		spawns = ["DeadEndArena1", "DeadEndArena2", "DeadEndArena3", "DeadEndArena4",
			"DeadEndArena5", "DeadEndArena6", "DeadEndArena7", "DeadEndArena8"]},
]
const DOOR_SLIDE_SHOW := 0.35   ## A sliding door stops this far short, so its edge stays visible.
const DOOR_OPEN_TIME := 1.2

## Status upgrades: bought at the terminals (and sometimes won from the chest). Each level is
## yours for the rest of the game (an overrun resets them). At a terminal the next level costs
## UPGRADE_PRICE + UPGRADE_PRICE_STEP * (level you have).
const UPGRADES := {
	"damage": {title = "DAMAGE", desc = "+10% damage", color = Color(1.0, 0.35, 0.25), max = 5},
	"rate": {title = "FASTER SHOOTING", desc = "+10% fire rate", color = Color(1.0, 0.55, 0.2), max = 5},
	"reload": {title = "FASTER RELOAD", desc = "+20% reload speed", color = Color(0.3, 0.6, 1.0), max = 5},
	"mag": {title = "AMMO CAPACITY", desc = "+25% magazine and spare ammo", color = Color(1.0, 0.78, 0.2), max = 5},
	"speed": {title = "MOVE SPEED", desc = "+6% move speed", color = Color(0.35, 0.95, 0.85), max = 5},
}
const UPGRADE_PRICE := 150
const UPGRADE_PRICE_STEP := 150   ## so levels cost 150, 300, 450, 600, 750
const MAG_STEP := 0.25        ## Ammo capacity: +25% magazine and spare ammo per level (at least +1).
const RELOAD_STEP := 0.2      ## Reload speed: +20% per level (level 5 = reloads in half the time).
const RATE_STEP := 0.1        ## Fire rate: +10% per level.
const DAMAGE_STEP := 0.1      ## Damage: +10% per level.
const SPEED_STEP := 0.06      ## Move speed: +6% per level.

## Class abilities: only at the terminals, one-time purchases, each class sees its own two.
## The keys are stored in the stats as "ab_<key>" = 1. What they do: wave_abilities.gd.
## (The script class names: the Outlaw is the Gunslinger scene.)
const CLASS_ABILITIES := {
	"Medic": [
		{key = "heal_circle", title = "HEAL CIRCLE", kind = "PASSIVE", price = 1000, color = Color(0.4, 1.0, 0.5),
			desc = "Heals you and allies within 7 m by 4 HP every second"},
		{key = "overcharge", title = "OVERCHARGE", kind = "ULTIMATE  [X]", price = 2000, color = Color(1.0, 0.75, 0.2),
			desc = "Aim at an ally: 2x damage, 2x speed and 25% less damage taken for 8 s (60 s cooldown)"},
	],
	"Bomber": [
		{key = "big_blast", title = "BIGGER BLASTS", kind = "PASSIVE", price = 1000, color = Color(1.0, 0.5, 0.2),
			desc = "+50% explosion radius (dynamite and death blast)"},
		{key = "blast_resist", title = "BLAST RESISTANCE", kind = "PASSIVE", price = 750, color = Color(0.7, 0.7, 0.75),
			desc = "Take 70% less damage from explosions (your own dynamite too)"},
	],
	"Sheriff": [
		{key = "charge", title = "CHARGE", kind = "ABILITY  [Q]", price = 1250, color = Color(0.95, 0.8, 0.4),
			desc = "Dash forward, hitting enemies in the way and throwing them back (8 s cooldown)"},
		{key = "absolute_unit", title = "ABSOLUTE UNIT", kind = "ULTIMATE  [X]", price = 2000, color = Color(1.0, 0.3, 0.25),
			desc = "Pulls every enemy within 20 m to you; +100 HP and 50% less damage taken for 10 s (70 s cooldown)"},
	],
	"Gunslinger": [
		{key = "knives", title = "KNIFE THROWING", kind = "MELEE", price = 1000, color = Color(0.8, 0.85, 0.95),
			desc = "Your bowie knife is thrown instead of stabbing: 90 damage, costs 1 revolver round, no reload"},
		{key = "invisible", title = "INVISIBLE", kind = "ULTIMATE  [X]", price = 2000, color = Color(0.6, 0.5, 1.0),
			desc = "Enemies can't see you for 8 s (60 s cooldown)"},
	],
}
const CLASS_TITLES := {"Medic": "MEDIC", "Bomber": "BOMBER", "Sheriff": "SHERIFF", "Gunslinger": "OUTLAW"}

## Extra abilities: only from the chest. Stored as "x_<key>" = 1.
const EXTRAS := {
	"crit": {title = "CRIT", rarity = "RARE", color = Color(1.0, 0.85, 0.2), desc = "10% chance for a hit to do 2x damage"},
	"heal_kill": {title = "HEAL ON KILL", rarity = "RARE", color = Color(0.4, 1.0, 0.5), desc = "+2 HP for every kill"},
	"dual": {title = "DUAL WIELD", rarity = "VERY RARE", color = Color(1.0, 0.4, 1.0), desc = "A second gun in your other hand: 2x magazine, 2x fire rate"},
}
const CRIT_CHANCE := 0.1
const HEAL_ON_KILL := 2
## The mystery chests (every func_chest in the map). Price for that player: CHEST_PRICE,
## + CHEST_PRICE_STEP more after every chest they open. What comes out (chances add up to 1):
const CHEST_PRICE := 250
## Money: every player gets WAVE_BONUS + WAVE_BONUS_PER_WAVE * wave when a wave is cleared
## (wave 1: $250, wave 5: $650), and kills pay the zombie's reward (zombie.gd) x KILL_MONEY_MULT.
const WAVE_BONUS := 150
const WAVE_BONUS_PER_WAVE := 100
const KILL_MONEY_MULT := 1.5
const CHEST_PRICE_STEP := 150
const CHEST_ODDS := {"status": 0.72, "crit": 0.12, "heal_kill": 0.11, "dual": 0.05}
const CHEST_RANGE := 2.6
const TERMINAL_RANGE := 2.4   ## How close (metres, sideways) you must be to a terminal to use it.
## Spawn choice: of the open spawn points, a new zombie comes from one of the SPAWN_NEAREST
## closest (path length) to a random living player - closer ones more often. Points nearer than
## SPAWN_MIN_PATH are skipped while there are others, so nobody pops up right next to a player.
const SPAWN_NEAREST := 3
const SPAWN_MIN_PATH := 8.0
const BOSS_EVERY := 3         ## Waves 3, 6, 9... have bosses: wave / 3 of them.

# --- State (server decides; clients get copies) -------------------------------------------------
var state := "intermission"     ## "intermission", "wave" or "overrun"
var wave := 0                   ## Current (or last) wave number; 0 before the first one.
var state_left := FIRST_INTERMISSION   ## Seconds left of the intermission / overrun banner.
var remaining := 0              ## Zombies still to kill this wave (alive + not spawned yet).
## Per player (key = combat id): {name, money, kills, chests, the UPGRADES levels, and "ab_*" /
## "x_*" = 1 for owned class abilities and extras}. Synced to everyone.
var stats := {}
## Money still needed to open each door (same order as DOORS; 0 = open). Synced to everyone.
var door_left: Array = []

var _zombies := {}              # zid -> zombie node (every peer)
var _zombie_root: Node3D
var _peers := {}                # server: client peer ids that have a player (get our messages)
var _next_zid := 0              # server
var _to_spawn := 0              # server: zombies of this wave not spawned yet
var _spawn_cd := 0.0            # server
var _bot_pay_cd := 0.0          # server
var _send_cd := 0.0             # server
var _sync_cd := 0.0             # server
var _spawn_points: Array = []   # [{name, pos}]
var _bosses_left := 0           # server: bosses still to come this wave
var _doors: Array = []          # [{parts: [{node, closed, offset}], centre, labels, open}]
var _door_bodies: Array = []    # the doors' collision bodies (zombies are told to ignore them)
var _terminals: Array = []      # upgrade terminal nodes (every peer)
var _menu = null                # the open terminal window (wave_upgrade_menu.gd) or null
var _menu_closed_frame := -1    # the F that closes the window must not open it again
var _chests: Array = []         # floor middle of every mystery chest (Vector3)
var _frontier := -1             # DOORS index of the newest opened door with spawns (see _active_spawn_points)
var _abilities: Node            # wave_abilities.gd (class abilities, every peer)
var _local_player: Node
var _hud: CanvasLayer
var _hud_wave: Label
var _hud_sub: Label
var _hud_money: Label
var _hud_prompt: Label
var _hud_banner: Label
var _hud_down: Label
var _hud_team: Label
var _hud_toast: Label
var _hud_powers: Label


func _ready() -> void:
	super._ready()   # pickups
	_zombie_root = Node3D.new()
	_zombie_root.name = "Zombies"
	add_child(_zombie_root)
	_spawn_points = _read_named_markers("EnemySpawns")
	_add_dead_end_spawns()
	_build_doors()
	_build_terminals()
	_build_chest()
	_abilities = WaveAbilities.new()
	_abilities.name = "Abilities"
	add_child(_abilities)
	if !level.get("is_dedicated_server"):
		_build_hud()
		add_child(RenderOptimizer.new())   # lamp shadow budget + occlusion culling
	_ensure_interact_action()


# --- Called by the level --------------------------------------------------------------------

## Server: someone (person or bot) got a player node. Late joiners get the whole current state.
func register_player(id: int, player_name: String, class_name_text: String) -> void:
	super.register_player(id, player_name, class_name_text)
	if !multiplayer.is_server(): return
	var restored = null
	if !stats.has(id):
		# Back after a host migration? Then they keep their money, kills and bought level-ups.
		restored = level.take_migrated_stats(id) if level.has_method("take_migrated_stats") else null
		if restored is Dictionary:
			stats[id] = restored
			stats[id].name = player_name
			# Put their upgrades back on the new body.
			_apply_levels_later(id)
		else:
			stats[id] = _fresh_stats(player_name)
	else:
		stats[id].name = player_name
	if id > 0 and id != multiplayer.get_unique_id():
		_peers[id] = true
		for zid in _zombies:
			var z = _zombies[zid]
			if !z.is_dead:
				_z_spawn.rpc_id(id, zid, z.kind, wave, z.global_position, z.is_boss)
		_sync_wave.rpc_id(id, state, wave, state_left, remaining)
		_sync_doors.rpc_id(id, door_left)
	elif id < 0 and !(restored is Dictionary):
		# Bots belong to the server: give a new bot body its upgrades.
		_apply_levels_later(id)
	_send_stats()


func unregister_player(id: int) -> void:
	_peers.erase(id)
	if multiplayer.is_server() and stats.erase(id):
		_send_stats()


## Host migration: the wave state a new host needs, including where the living zombies are
## and how hurt they are. The scoreboard/money is copied by the level.
func migration_state() -> Dictionary:
	var zs := []
	for z in _zombies.values():
		if is_instance_valid(z) and !z.is_dead: zs.append([z.kind, z.global_position, z.health, z.is_boss])
	return {"state": state, "wave": wave, "state_left": state_left, "remaining": remaining,
		"to_spawn": _to_spawn, "bosses_left": _bosses_left, "zombies": zs, "doors": door_left.duplicate()}


## Host migration: the new host carries on with the same wave and zombies.
func restore_migration(d: Dictionary) -> void:
	state = str(d.get("state", state))
	wave = int(d.get("wave", wave))
	state_left = float(d.get("state_left", state_left))
	remaining = int(d.get("remaining", remaining))
	_to_spawn = int(d.get("to_spawn", 0))
	_bosses_left = int(d.get("bosses_left", 0))
	var dl: Array = d.get("doors", [])
	if dl.size() == DOORS.size(): _sync_doors(dl)
	for z in d.get("zombies", []):
		_next_zid += 1
		_z_spawn(_next_zid, str(z[0]), wave, z[1], z.size() > 3 and bool(z[3]))   # local only: clients get them when they register
		if z.size() > 2 and _zombies.has(_next_zid): _zombies[_next_zid].health = int(z[2])


## Our own player node exists (first spawn, or a new body after a class change):
## put our upgrades on it.
func bind_local_player(p: Node) -> void:
	_local_player = p
	if stats.has(p.combat_id):
		_apply_levels(p, _levels_of(stats[p.combat_id]))


## Bots find targets through this (see level.get_combat_targets): living zombies.
func get_extra_targets() -> Array:
	var out := []
	for z in _zombies.values():
		if is_instance_valid(z) and !z.is_dead: out.append(z)
	return out


# --- Server: the wave director ------------------------------------------------------------------

func _process(delta: float) -> void:
	if multiplayer.multiplayer_peer == null: return
	if multiplayer.is_server():
		_server_tick(delta)
	else:
		state_left = maxf(state_left - delta, 0.0)   # count down locally between syncs
	_hold_or_revive_local_players()
	_update_doors()
	_update_hud()


func _server_tick(delta: float) -> void:
	var players: Array = level._players()
	if players.is_empty(): return   # empty dedicated server: freeze everything
	match state:
		"intermission":
			state_left -= delta
			if state_left <= 0.0:
				_start_wave(wave + 1)
		"wave":
			_spawn_cd -= delta
			var extra := players.size() - 1
			var max_alive := mini(MAX_ALIVE_BASE + MAX_ALIVE_PER_WAVE * wave + MAX_ALIVE_PER_PLAYER * extra, MAX_ALIVE_CAP)
			if _to_spawn > 0 and _spawn_cd <= 0.0 and _alive_count() < max_alive:
				_spawn_cd = maxf(SPAWN_INTERVAL - SPAWN_INTERVAL_STEP * (wave - 1), SPAWN_INTERVAL_MIN) / (1.0 + 0.25 * extra)
				_to_spawn -= 1
				_spawn_zombie()
			remaining = _to_spawn + _alive_count()
			if remaining == 0:
				_wave_cleared()
			elif players.all(func(p): return p.is_dead):
				_overrun()
		"overrun":
			state_left -= delta
			if state_left <= 0.0:
				_reset_game()
	_bot_pay_cd -= delta
	if _bot_pay_cd <= 0.0:
		_bot_pay_cd = BOT_PAY_CHECK
		for p in players:
			if p.combat_id >= 0 or p.is_dead or int(stats.get(p.combat_id, {}).get("money", 0)) <= 0: continue
			var idx := _door_near(p, 0.5)
			if idx >= 0: _pay_door(p.combat_id, idx)
	# Positions of every zombie, ~15 times a second, in one message.
	_send_cd -= delta
	if _send_cd <= 0.0:
		_send_cd = STATE_SEND_INTERVAL
		_send_zombie_states()
	_sync_cd -= delta
	if _sync_cd <= 0.0:
		_sync_cd = 1.0
		_to_clients("_sync_wave", [state, wave, state_left, remaining])


func _start_wave(n: int) -> void:
	wave = n
	state = "wave"
	var players := float(level._players().size())
	_to_spawn = int((5 + 3 * n) * (1.0 + 0.5 * (players - 1.0)))
	_bosses_left = floori(float(n) / BOSS_EVERY) if n % BOSS_EVERY == 0 else 0
	remaining = _to_spawn
	_spawn_cd = 2.0
	_to_all("_sync_wave", [state, wave, 0.0, remaining])
	if _bosses_left > 0:
		_to_all("_banner", ["WAVE %d   -   BOSS WAVE" % n, Color(1, 0.2, 0.15)])
	else:
		_to_all("_banner", ["WAVE %d" % n, Color(1, 0.35, 0.25)])


func _wave_cleared() -> void:
	var bonus := WAVE_BONUS + WAVE_BONUS_PER_WAVE * wave
	for id in stats: stats[id].money += bonus
	_send_stats()
	# Everyone still standing gets their spare ammo back (dead players respawn with full ammo anyway).
	for p in level._players():
		if !p.is_dead: p.receive_ammo.rpc_id(1 if p.combat_id < 0 else p.combat_id, 1.0)
	state = "intermission"
	state_left = INTERMISSION
	_to_all("_sync_wave", [state, wave, state_left, 0])
	_to_all("_banner", ["WAVE %d CLEARED   +$%d" % [wave, bonus], Color(0.5, 1, 0.5)])
	_to_all("_toast", ["Ammo refilled", Color(1, 0.85, 0.3)])


func _overrun() -> void:
	state = "overrun"
	state_left = OVERRUN_TIME
	_to_all("_sync_wave", [state, wave, state_left, remaining])
	_to_all("_banner", ["OVERRUN!  You survived %d wave%s" % [wave - 1, "" if wave - 1 == 1 else "s"], Color(1, 0.2, 0.2)])


## Back to the start: no zombies, no money, no upgrades, doors shut, wave 0.
func _reset_game() -> void:
	for zid in _zombies.keys():
		_to_all("_z_kill", [zid])
	for id in stats:
		stats[id] = _fresh_stats(stats[id].name)
		_send_levels(id)
	_send_stats()
	_to_all("_sync_doors", [DOORS.map(func(dd): return dd.price)])
	wave = 0
	_to_spawn = 0
	_bosses_left = 0
	state = "intermission"
	state_left = FIRST_INTERMISSION
	_to_all("_sync_wave", [state, wave, state_left, 0])


func _alive_count() -> int:
	var n := 0
	for z in _zombies.values():
		if !z.is_dead: n += 1
	return n


## Picks the kind for the next zombie: spiders from wave 1, runners from wave 2, brutes from wave 4.
func _roll_kind() -> String:
	var r := randf()
	if wave >= 4 and r < 0.1: return "brute"
	if r < 0.1 + (0.15 if wave == 1 else 0.2): return "spider"
	if wave >= 2 and r < 0.55: return "runner"
	return "walker"


## TESTING: the host presses a key to drop an enemy 8 m in front of themselves (any time, also
## between waves): F5 walker (Straw Reaper), F6 runner (Ribbed Hollow), F7 brute (Grog), F8 spider,
## F9 a random BOSS. F10 gives you +$5000.
## Only the server can spawn enemies, so this does nothing on clients.
## Remove this function when you don't need it any more.
const TEST_SPAWN_KEYS := {KEY_F5: "walker", KEY_F6: "runner", KEY_F7: "brute", KEY_F8: "spider", KEY_F9: "boss"}
const TEST_MONEY_KEY := KEY_F10   ## Testing: +TEST_MONEY for you (host only).
const TEST_MONEY := 5000
func _unhandled_input(event: InputEvent) -> void:
	if !(event is InputEventKey) or !event.pressed or event.echo: return
	if multiplayer.multiplayer_peer == null or !multiplayer.is_server(): return
	var me := _me()
	if me == null: return
	if event.physical_keycode == TEST_MONEY_KEY and stats.has(me.combat_id):
		stats[me.combat_id].money = int(stats[me.combat_id].money) + TEST_MONEY
		_send_stats()
		_toast("+$%d (test money)" % TEST_MONEY, Color(1, 0.85, 0.3))
		return
	if !TEST_SPAWN_KEYS.has(event.physical_keycode): return
	var fwd: Vector3 = -me.global_transform.basis.z
	fwd.y = 0.0
	var pos: Vector3 = me.global_position + fwd.normalized() * 8.0
	var q := PhysicsRayQueryParameters3D.create(pos + Vector3.UP * 3.0, pos + Vector3.DOWN * 6.0, 1)
	var hit: Dictionary = me.get_world_3d().direct_space_state.intersect_ray(q)
	if !hit.is_empty(): pos = hit.position
	_next_zid += 1
	var kind: String = TEST_SPAWN_KEYS[event.physical_keycode]
	var boss := kind == "boss"
	if boss: kind = ["walker", "runner", "brute", "spider"].pick_random()
	_to_all("_z_spawn", [_next_zid, kind, maxi(wave, 1), pos + Vector3.UP * 0.3, boss])


## The zombie just taken off _to_spawn. Bosses are mixed in at random moments: each spawn is a boss
## with chance (bosses left / zombies left), so they're spread over the whole wave.
func _spawn_zombie() -> void:
	_next_zid += 1
	var boss := _bosses_left > 0 and randf() * float(_to_spawn + 1) < float(_bosses_left)
	if boss:
		_bosses_left -= 1
		_to_all("_toast", ["A BOSS IS COMING!", Color(1, 0.35, 0.25)])
	_to_all("_z_spawn", [_next_zid, _roll_kind(), wave, _pick_spawn_point(), boss])


## Where the next zombie appears: an open EnemySpawns marker close to a living player (see
## _choose_spawn_marker; + a little jitter so they don't stack), or - without markers - a point
## on a 40 m circle around the players. `near` = the player to spawn close to (null = random).
var _warned_markers := {}

func _pick_spawn_point(near: Node3D = null) -> Vector3:
	var jitter := Vector3(randf_range(-4, 4), 0.5, randf_range(-4, 4))
	if !_spawn_points.is_empty():
		var marker := _choose_spawn_marker(near)
		# The markers sit at the back of narrow dead-end corridors, so only a little jitter -
		# a big one could snap the zombie onto floor on the other side of the corridor wall.
		jitter = Vector3(randf_range(-0.6, 0.6), 0.5, randf_range(-0.6, 0.6))
		return _on_navmesh(marker + jitter, marker)
	var centre := Vector3.ZERO
	var ps: Array = level._players()
	for p in ps: centre += p.global_position
	if !ps.is_empty(): centre /= ps.size()
	var a := randf() * TAU
	return centre + Vector3(cos(a), 0, sin(a)) * 40.0 + jitter + Vector3.UP


## Of the open spawn markers, one of the SPAWN_NEAREST closest to a player, counted along the
## zombies' navigation paths (a marker 10 m away through a wall but 120 m around is far).
## The nearest is picked most often (weights 3:2:1). Markers closer than SPAWN_MIN_PATH are only
## used if there's nothing else. Without a navigation mesh: any open marker.
func _choose_spawn_marker(near: Node3D) -> Vector3:
	var open := _active_spawn_points()
	if near == null or !is_instance_valid(near) or near.get("is_dead"):
		var alive: Array = level._players().filter(func(p): return !p.is_dead)
		near = alive.pick_random() if !alive.is_empty() else null
	var map: RID = level.get_meta("zombie_nav_map") if level.has_meta("zombie_nav_map") else RID()
	if near == null or open.size() <= 1 or !map.is_valid() or NavigationServer3D.map_get_iteration_id(map) == 0:
		return open.pick_random()
	var target: Vector3 = near.global_position
	var scored: Array = []   # [path length, marker]
	for m: Vector3 in open:
		scored.append([_path_length(map, m, target), m])
	scored.sort_custom(func(a, b): return a[0] < b[0])
	var far_enough := scored.filter(func(e): return e[0] >= SPAWN_MIN_PATH)
	if !far_enough.is_empty(): scored = far_enough
	var n := mini(SPAWN_NEAREST, scored.size())
	var weights := [3.0, 2.0, 1.0, 1.0, 1.0]
	var total := 0.0
	for i in n: total += weights[i]
	var r := randf() * total
	for i in n:
		r -= weights[i]
		if r <= 0.0: return scored[i][1]
	return scored[0][1]


## Length of the zombies' path between two points. If the path can't get there (it ends far
## from `to`), a big penalty plus the straight distance, so reachable markers always win.
func _path_length(map: RID, from: Vector3, to: Vector3) -> float:
	var path := NavigationServer3D.map_get_path(map, from, to, true)
	if path.size() < 2: return 10000.0 + from.distance_to(to)
	var length := 0.0
	for i in range(1, path.size()): length += path[i].distance_to(path[i - 1])
	var miss := path[path.size() - 1].distance_to(NavigationServer3D.map_get_closest_point(map, to))
	if miss > 3.0: length += 10000.0
	return length


## Moves a spawn point onto walkable floor (the bots' navigation mesh), so the jitter can't put a
## zombie inside a wall, outside the building or on the wrong side of it. A marker that is far
## from any floor (e.g. left over from an older version of the map) is reported once.
func _on_navmesh(p: Vector3, marker: Vector3) -> Vector3:
	var map: RID = level.get_meta("zombie_nav_map") if level.has_meta("zombie_nav_map") else level.get_world_3d().navigation_map
	if NavigationServer3D.map_get_iteration_id(map) == 0: return p
	var c := NavigationServer3D.map_get_closest_point(map, p)
	if c.distance_to(p) > 2.0:   # the jitter went through a wall: use the marker itself
		c = NavigationServer3D.map_get_closest_point(map, marker)
	if c.distance_to(marker) > 6.0:
		if !_warned_markers.has(marker):
			_warned_markers[marker] = true
			push_warning("[waves] EnemySpawns marker at %s is not near any walkable floor" % marker)
		return p
	return c + Vector3.UP * 0.3


## Server, called by a zombie: its health hit 0 (or it fell off the map, killer 0).
func zombie_killed(z: Node, killer_id: int) -> void:
	if !multiplayer.is_server() or z.is_dead: return
	if stats.has(killer_id):
		stats[killer_id].money += roundi(z.reward * KILL_MONEY_MULT)
		stats[killer_id].kills += 1
		_send_stats()
		if has_perk(killer_id, "x_heal_kill"):
			var k = level.get_node_or_null(str(killer_id))
			if k and !k.is_dead: k.receive_heal.rpc_id(k.get_multiplayer_authority(), HEAL_ON_KILL)
	_to_all("_z_kill", [z.zid])


## Server, called by a zombie that wandered far away: put it back at a spawn point near the
## player it was after.
func relocate_zombie(z: Node3D) -> void:
	var t = z.get("_target")
	z.global_position = _pick_spawn_point(t if is_instance_valid(t) else null)
	z.velocity = Vector3.ZERO


## Server, for zombie brains: the closest player that is alive (or null). Class abilities
## change it (wave_abilities.gd): a Sheriff's Absolute Unit pulls every zombie within its radius,
## and invisible Outlaws aren't seen at all.
func nearest_living_player(from: Vector3) -> Node3D:
	var taunt: Node3D = _abilities.taunter_near(from) if _abilities else null
	if taunt: return taunt
	var best: Node3D = null
	var best_d := INF
	for p in level._players():
		if p.is_dead: continue
		if _abilities and _abilities.is_invisible(p.combat_id): continue
		var d: float = from.distance_squared_to(p.global_position)
		if d < best_d:
			best_d = d
			best = p
	return best


## Server, for zombie brains: a push away from zombies that are too close (keeps the horde
## spread out instead of walking in one single file). O(n) per zombie, run twice a second each.
func separation_push(me: Node3D) -> Vector3:
	var push := Vector3.ZERO
	var my_pos := me.global_position
	for z in _zombies.values():
		if z == me or z.is_dead: continue
		var off: Vector3 = my_pos - z.global_position
		off.y = 0.0
		var d2 := off.length_squared()
		if d2 < 1.44 and d2 > 0.0001:   # closer than 1.2 m
			push += off / sqrt(d2) * (1.2 - sqrt(d2))
	return push.limit_length(1.0)


func _send_zombie_states() -> void:
	if _peers.is_empty(): return
	var ids := PackedInt32Array()
	var pos := PackedVector3Array()
	var yaw := PackedFloat32Array()
	var flags := PackedByteArray()
	for zid in _zombies:
		var z = _zombies[zid]
		if z.is_dead: continue
		ids.append(zid)
		pos.append(z.global_position)
		yaw.append(z.rotation.y)
		flags.append(1 if z.attacking else 0)
	_to_clients("_z_states", [ids, pos, yaw, flags])


# --- Zombie messages (server -> everyone) ---------------------------------------------------------

@rpc("authority", "reliable")
func _z_spawn(zid: int, kind: String, p_wave: int, pos: Vector3, boss: bool) -> void:
	if _zombies.has(zid): return
	var z := Zombie.new()
	z.name = "Z%d" % zid
	z.zid = zid
	z.game_mode = self
	z.setup(kind, p_wave)
	if boss: z.make_boss()
	z.position = pos   # the Zombies holder sits at the world origin, so this is the world position
	z.rotation.y = randf() * TAU
	_zombie_root.add_child(z)
	_zombies[zid] = z
	# Zombies walk through the doors (open or not) - see DOORS.
	for b in _door_bodies:
		if is_instance_valid(b): z.add_collision_exception_with(b)


@rpc("authority", "reliable")
func _z_kill(zid: int) -> void:
	var z = _zombies.get(zid)
	_zombies.erase(zid)
	if z and is_instance_valid(z):
		z.die_visual()


@rpc("authority", "unreliable_ordered")
func _z_states(ids: PackedInt32Array, pos: PackedVector3Array, yaw: PackedFloat32Array, flags: PackedByteArray) -> void:
	for i in ids.size():
		var z = _zombies.get(ids[i])
		if z == null or z.is_dead: continue
		z.net_position = pos[i]
		z.net_yaw = yaw[i]
		z.attacking = flags[i] == 1


@rpc("authority", "reliable")
func _sync_wave(p_state: String, p_wave: int, p_left: float, p_remaining: int) -> void:
	state = p_state
	wave = p_wave
	state_left = p_left
	remaining = p_remaining


@rpc("authority", "reliable")
func _sync_stats(p_stats: Dictionary) -> void:
	stats = p_stats


@rpc("authority", "reliable")
func _banner(text: String, color: Color) -> void:
	if _hud_banner == null: return
	_hud_banner.text = text
	_hud_banner.add_theme_color_override("font_color", color)
	_hud_banner.modulate.a = 1.0
	_hud_banner.scale = Vector2.ONE * 1.3
	var tw := _hud_banner.create_tween()
	tw.tween_property(_hud_banner, "scale", Vector2.ONE, 0.25).set_trans(Tween.TRANS_BACK)
	tw.tween_interval(2.2)
	tw.tween_property(_hud_banner, "modulate:a", 0.0, 0.8)


func _send_stats() -> void:
	_to_clients("_sync_stats", [stats])


## Runs the method here and sends it to every registered client.
func _to_all(method: String, args: Array) -> void:
	callv(method, args)
	_to_clients(method, args)


## Sends an RPC to every client that has a player (see _peers at the top).
func _to_clients(method: String, args: Array) -> void:
	for id in _peers:
		callv("rpc_id", [id, method] + args)


## Like _to_all, for an RPC on another node that exists on every peer (wave_abilities.gd).
func _to_all_node(node: Node, method: String, args: Array) -> void:
	node.callv(method, args)
	for id in _peers:
		node.callv("rpc_id", [id, method] + args)


# --- Dead players wait for the next intermission ----------------------------------------------

## Every peer looks after the players it OWNS (its own player; the server also its bots):
## during a wave (and the overrun banner) a dead one's respawn timer is held; between waves it
## is released so they come straight back.
func _hold_or_revive_local_players() -> void:
	var holding := state == "wave" or state == "overrun"
	for p in level._players():
		if !p.is_multiplayer_authority() or !p.is_dead: continue
		if holding:
			if p._respawn_left < 9000.0: p._respawn_left = 99999.0
		elif p._respawn_left > 1.5:
			p._respawn_left = 1.0 + randf()


# --- Doors ------------------------------------------------------------------------------------------

## A door panel by its name in DOORS ("entity_3_func_moving_obj" = the 3rd door entity in the
## map). FuncGodot numbers ALL entities together, so adding another entity before the doors in
## TrenchBroom (the chest!) shifts their names - so this counts the func_moving_obj nodes in
## order instead of trusting the exact number.
func _door_part(map: Node, part_name: String) -> Node3D:
	if map == null: return null
	var nth := part_name.get_slice("_", 1).to_int()
	var doors: Array = map.get_children().filter(func(c): return String(c.name).ends_with("_func_moving_obj"))
	doors.sort_custom(func(a, b): return String(a.name).get_slice("_", 1).to_int() < String(b.name).get_slice("_", 1).to_int())
	if nth >= 1 and nth <= doors.size(): return doors[nth - 1] as Node3D
	return map.get_node_or_null(part_name) as Node3D


## Finds the door panels in the map, gives them collision (func_moving_obj entities are just
## meshes) and price signs. Called on every peer.
func _build_doors() -> void:
	var map := level.get_node_or_null("FuncGodotMap")
	for i in DOORS.size():
		var cfg: Dictionary = DOORS[i]
		var parts := []
		var centre := Vector3.ZERO
		var top := -INF
		for part_name in cfg.parts:
			var node: Node3D = _door_part(map, part_name)
			var mi: MeshInstance3D = null
			if node:
				for c in node.get_children():
					if c is MeshInstance3D: mi = c
			if mi == null or mi.mesh == null:
				push_warning("[waves] door part '%s' not found in FuncGodotMap" % part_name)
				continue
			# Since func_moving_obj got the Team vs Team door script (team_door.gd), a rebuilt map
			# makes these panels team doors that open by themselves for anyone walking up. Here
			# they're paid doors instead: switch that logic and its own collision off (the DoorBody
			# below does the blocking, and zombies know to walk through it).
			if node.has_method("is_team_door"):
				node.set_physics_process(false)
				if node is CollisionObject3D:
					node.collision_layer = 0
					node.collision_mask = 0
			var box: AABB = mi.transform * mi.mesh.get_aabb()
			# Solid on the world layer: blocks players, bots and bullets. Zombies get a collision
			# exception (see _z_spawn); the navigation bakers skip anything in "nav_ignore".
			var body := AnimatableBody3D.new()
			body.name = "DoorBody"
			body.sync_to_physics = false
			body.collision_layer = 0b01
			body.collision_mask = 0
			body.add_to_group("nav_ignore")
			var col := CollisionShape3D.new()
			var shape := BoxShape3D.new()
			shape.size = box.size
			col.shape = shape
			col.position = box.get_center()
			body.add_child(col)
			node.add_child(body)
			_door_bodies.append(body)
			var world_centre: Vector3 = node.global_transform * box.get_center()
			parts.append({node = node, closed = node.position, box = box, centre = world_centre})
			centre += world_centre
			top = maxf(top, (node.global_transform * box.end).y)
		if parts.is_empty():
			_doors.append({parts = [], centre = Vector3.ZERO, labels = [], open = false, floor = Vector3.ZERO})
			continue
		centre /= parts.size()
		for part in parts:
			var box: AABB = part.box
			if cfg.motion == "slide":
				# Along the panel's long side, away from the middle of the doorway.
				var along := Vector3.RIGHT if box.size.x >= box.size.z else Vector3.BACK
				var side := signf((part.centre - centre).dot(along))
				if side == 0.0: side = 1.0
				# Not quite all the way: DOOR_SLIDE_SHOW metres stay sticking out of the wall.
				part.offset = along * side * maxf(maxf(box.size.x, box.size.z) - DOOR_SLIDE_SHOW, 0.2)
			else:
				part.offset = Vector3.UP * (box.size.y - 0.05)
		# Price signs on both faces of the door, near its top (above it is usually wall).
		var labels := []
		if !level.get("is_dedicated_server"):
			var b0: AABB = parts[0].box
			var normal := Vector3.RIGHT if b0.size.x < b0.size.z else Vector3.BACK
			var thick := minf(b0.size.x, b0.size.z)
			for side in [-1.0, 1.0]:
				# One sign per side, floating a little in front of the door; only the one on the
				# viewer's side is shown (the doors are see-through grates).
				var label := Label3D.new()
				label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
				label.font_size = 56
				label.pixel_size = 0.005
				label.outline_size = 14
				label.modulate = Color(1, 0.85, 0.3)
				add_child(label)
				label.global_position = Vector3(centre.x, top - 0.55, centre.z) + normal * side * (thick * 0.5 + 0.6)
				label.set_meta("side", normal * side)
				labels.append(label)
		var bottom := INF
		for part in parts: bottom = minf(bottom, (part.node.global_transform * part.box.position).y)
		_doors.append({parts = parts, centre = centre, labels = labels, open = false, floor = Vector3(centre.x, bottom + 0.1, centre.z)})
	door_left = DOORS.map(func(d): return d.price)
	# Free doors start open (no slide animation).
	for i in _doors.size():
		if int(DOORS[i].price) > 0: continue
		_doors[i].open = true
		for part in _doors[i].parts:
			part.node.position = part.closed + part.offset


## Every frame: price signs, and the "[F] pay into the door" prompt for the local player.
func _update_doors() -> void:
	for i in _doors.size():
		var d: Dictionary = _doors[i]
		var cam := get_viewport().get_camera_3d()
		for label in d.labels:
			var facing: bool = cam != null and (cam.global_position - d.centre).dot(label.get_meta("side")) > 0.0
			label.visible = !d.open and facing
			label.text = "%s\n$%d" % [DOORS[i].title, int(door_left[i])]
	var me := _me()
	if me == null or _hud_prompt == null: return
	if _menu and (me.is_dead or _terminal_near(me, 1.0) < 0): _close_menu()
	var idx := _door_near(me)
	if idx < 0 or me.is_dead:
		_hud_prompt.text = ""
		var can_press := Input.is_action_just_pressed("interact") and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and Engine.get_process_frames() != _menu_closed_frame
		if !me.is_dead and _menu == null and _terminal_near(me) >= 0:
			_hud_prompt.text = "[F]  Upgrade terminal"
			if can_press: _open_menu()
		elif !me.is_dead and _menu == null and _chest_near(me) >= 0:
			var cs: Dictionary = stats.get(me.combat_id, {})
			var cprice := chest_price(cs)
			_hud_prompt.text = "[F]  Mystery chest   $%d" % cprice
			if int(cs.get("money", 0)) < cprice: _hud_prompt.text += "   (not enough money)"
			elif can_press: _request_chest.rpc_id(1)
		return
	var money := int(stats.get(me.combat_id, {}).get("money", 0))
	var put := mini(money, int(door_left[idx]))
	if put > 0:
		_hud_prompt.text = "[F]  Put $%d into the door   ($%d left)" % [put, int(door_left[idx])]
	else:
		_hud_prompt.text = "Door: $%d left   -   kill zombies for money" % int(door_left[idx])
	if put > 0 and Input.is_action_just_pressed("interact") and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_request_door.rpc_id(1, idx)


## Index of the closed door this player is standing at, or -1.
func _door_near(p: Node3D, extra := 0.0) -> int:
	for i in _doors.size():
		var d: Dictionary = _doors[i]
		if d.open or d.parts.is_empty(): continue
		var off: Vector3 = p.global_position - d.centre
		if Vector2(off.x, off.z).length() <= INTERACT_RANGE + extra and absf(off.y + 1.0) < 3.0:
			return i
	return -1


## Player -> server: "put my money into door idx". Takes as much as the player has, up to what's
## still missing. The server checks everything (never trust a client).
@rpc("any_peer", "call_local", "reliable")
func _request_door(idx: int) -> void:
	if !multiplayer.is_server() or idx < 0 or idx >= DOORS.size(): return
	var id := multiplayer.get_remote_sender_id()
	if id == 0: id = multiplayer.get_unique_id()
	var p = level.get_node_or_null(str(id))
	if p == null or p.is_dead or !stats.has(id) or _door_near(p, 1.0) != idx: return
	_pay_door(id, idx)


## Server: player `id` puts as much of their money as is still missing into door `idx`.
func _pay_door(id: int, idx: int) -> void:
	if int(door_left[idx]) <= 0 or !stats.has(id): return
	var put := mini(int(stats[id].money), int(door_left[idx]))
	if put <= 0: return
	stats[id].money -= put
	door_left[idx] = int(door_left[idx]) - put
	_send_stats()
	_to_all("_sync_doors", [door_left])
	if door_left[idx] <= 0:
		_to_all("_toast", ["%s opened the door!" % stats[id].name, Color(0.6, 1, 0.6)])
	else:
		_to_all("_toast", ["%s put $%d into the door   ($%d left)" % [stats[id].name, put, door_left[idx]], Color(1, 0.85, 0.3)])


## Bot brain hook (bot_brain.gd asks this when picking where to walk): a bot with money heads
## for the first door that still needs paying, and pays when it gets there (see _server_tick).
## Doors further in come after the earlier ones, so bots don't try to reach door 3 through door 2.
func bot_goal(bot: Node) -> Variant:
	var money := int(stats.get(bot.combat_id, {}).get("money", 0))
	if money < 100: return null
	for i in _doors.size():
		var d: Dictionary = _doors[i]
		if d.open or d.parts.is_empty(): continue
		return d.floor
	return null


## Server -> everyone: money left per door. A door at 0 slides/lifts open; a door that's owed
## money again (game reset) snaps shut.
@rpc("authority", "reliable")
func _sync_doors(left: Array) -> void:
	door_left = left.duplicate()
	for i in mini(_doors.size(), door_left.size()):
		var d: Dictionary = _doors[i]
		var should_open: bool = int(door_left[i]) <= 0
		if should_open == d.open: continue
		d.open = should_open
		# The newest opened door with dead ends of its own decides where zombies come from.
		if should_open and i < DOORS.size() and !DOORS[i].spawns.is_empty(): _frontier = i
		for part in d.parts:
			var node: Node3D = part.node
			if node.has_meta("door_tween"):
				var old: Tween = node.get_meta("door_tween")
				if old and old.is_valid(): old.kill()
			if should_open:
				var tw := node.create_tween()
				tw.tween_property(node, "position", part.closed + part.offset, DOOR_OPEN_TIME).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN_OUT)
				node.set_meta("door_tween", tw)
			else:
				node.position = part.closed


## The spawn markers zombies may use now: only those of the newest opened area (see below).
func _active_spawn_points() -> Array:
	# The "frontier": the door opened MOST RECENTLY that has dead ends of its own (DOORS spawns).
	# Only its spawns are used - the dead ends behind earlier doors go quiet once a new door opens,
	# so zombies come from between the last door you opened and the next locked one. Doors
	# without spawns don't move it. (Tracked in _sync_doors on every peer, so a migrated host
	# knows it too.) After a reset, or if that door is shut again: the furthest open one.
	var frontier := _frontier
	if frontier < 0 or frontier >= _doors.size() or !_doors[frontier].open:
		frontier = -1
		for i in DOORS.size():
			if i < _doors.size() and _doors[i].open and !DOORS[i].spawns.is_empty(): frontier = i
		_frontier = frontier
	var listed := {}
	for d in DOORS:
		for n in d.spawns: listed[n] = true
	var active := {}
	if frontier >= 0:
		for n in DOORS[frontier].spawns: active[n] = true
	var out := []
	for sp in _spawn_points:
		# Markers no door lists are always on (so a new dead end works before it's added to DOORS).
		if active.has(sp.name) or !listed.has(sp.name): out.append(sp.pos)
	if out.is_empty():
		for sp in _spawn_points: out.append(sp.pos)
	return out


## Every DeadEnds/<Name> node without an EnemySpawns/DeadEnd<Name> marker gets a spawn point of
## its own, so a new dead end only needs its DeadEnds node (copy an existing one, like Upper3):
## the point is 0.3 m in front of the node's middle, 0.9 m lower (the floor + 1 m in that layout).
func _add_dead_end_spawns() -> void:
	var holder := level.get_node_or_null("DeadEnds")
	if holder == null: return
	var have := {}
	for sp in _spawn_points: have[sp.name] = true
	for n in holder.get_children():
		if !(n is Node3D) or have.has("DeadEnd" + String(n.name)): continue
		var pos: Vector3 = (n as Node3D).global_transform * Vector3(0, -0.9, -0.3)
		_spawn_points.append({name = "DeadEnd" + String(n.name), pos = pos})


# --- Upgrade terminals ----------------------------------------------------------------------------

## An upgrade terminal (TV on a table) on every ComputerPoints marker. Every peer builds them
## (the server needs their positions to check purchases, clients to see and use them).
func _build_terminals() -> void:
	var holder := level.get_node_or_null("ComputerPoints")
	if holder == null: return
	for m in holder.get_children():
		if !(m is Node3D): continue
		var t: Node3D = UpgradeTerminal.new()
		t.name = "Terminal_" + String(m.name)
		t.position = (m as Node3D).global_position
		add_child(t)
		_terminals.append(t)


## Index of the terminal this player stands at, or -1.
func _terminal_near(p: Node3D, extra := 0.0) -> int:
	for i in _terminals.size():
		var t: Node3D = _terminals[i]
		var off: Vector3 = p.global_position - t.global_position
		if Vector2(off.x, off.z).length() <= TERMINAL_RANGE + extra and absf(off.y) < 2.5:
			return i
	return -1


## Price of the next level of upgrade `key` for these stats (-1 = already at max).
func upgrade_price(s: Dictionary, key: String) -> int:
	var lv := int(s.get(key, 0))
	if lv >= int(UPGRADES[key].max): return -1
	return UPGRADE_PRICE + UPGRADE_PRICE_STEP * lv


func _open_menu() -> void:
	var me := _me()
	if me == null or _hud == null: return
	_menu = UpgradeMenu.new()
	var status_rows := []
	for k in UPGRADES:
		status_rows.append({key = k, title = UPGRADES[k].title, desc = UPGRADES[k].desc, color = UPGRADES[k].color})
	var class_rows := []
	var cls := class_of(me)
	for a: Dictionary in CLASS_ABILITIES.get(cls, []):
		class_rows.append({key = "ab_" + a.key, title = a.title, desc = a.desc, color = a.color})
	var sections := [{title = "STATUS UPGRADES", rows = status_rows}]
	if !class_rows.is_empty():
		sections.append({title = "%s ABILITIES" % CLASS_TITLES.get(cls, cls.to_upper()), rows = class_rows})
	_menu.build("UPGRADE TERMINAL", sections)
	_menu.buy.connect(func(key: String): _request_upgrade.rpc_id(1, key))
	_menu.closed.connect(_close_menu)
	_hud.add_child(_menu)
	me.input_enabled = false
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_refresh_menu()


func _close_menu() -> void:
	if _menu == null: return
	_menu.queue_free()
	_menu = null
	_menu_closed_frame = Engine.get_process_frames()
	var me := _me()
	if me: me.input_enabled = true
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)


func _refresh_menu() -> void:
	var me := _me()
	if _menu == null or me == null: return
	var s: Dictionary = stats.get(me.combat_id, {})
	var info := {}
	for k in UPGRADES:
		info[k] = {label = "%d / %d" % [int(s.get(k, 0)), UPGRADES[k].max], price = upgrade_price(s, k), done = "MAX"}
	for a: Dictionary in CLASS_ABILITIES.get(class_of(me), []):
		var owned := int(s.get("ab_" + a.key, 0)) > 0
		info["ab_" + a.key] = {label = a.kind, price = -1 if owned else int(a.price), done = "OWNED"}
	_menu.refresh(int(s.get("money", 0)), info)


## While the terminal window is open, F or Esc closes it (and Esc doesn't also open the pause menu).
func _input(event: InputEvent) -> void:
	if _menu == null: return
	if event.is_action_pressed("ui_cancel") or event.is_action_pressed("interact"):
		get_viewport().set_input_as_handled()
		_close_menu()


## The class ability `key` ("ab_charge") of this player's class, or {} if it isn't one.
func _class_ability(p: Node, key: String) -> Dictionary:
	for a: Dictionary in CLASS_ABILITIES.get(class_of(p), []):
		if "ab_" + a.key == key: return a
	return {}


## Player -> server: "buy one level of status upgrade `key`" or "buy class ability `key`"
## ("ab_..."). The server checks the player is alive, standing at a terminal, it's for their
## class, not maxed / owned yet, and that they have the money.
@rpc("any_peer", "call_local", "reliable")
func _request_upgrade(key: String) -> void:
	if !multiplayer.is_server(): return
	var id := multiplayer.get_remote_sender_id()
	if id == 0: id = multiplayer.get_unique_id()
	var p = level.get_node_or_null(str(id))
	if p == null or p.is_dead or !stats.has(id) or _terminal_near(p, 1.0) < 0: return
	var s: Dictionary = stats[id]
	if key.begins_with("ab_"):
		var a := _class_ability(p, key)
		if a.is_empty() or int(s.get(key, 0)) > 0 or int(s.money) < int(a.price): return
		s.money = int(s.money) - int(a.price)
		s[key] = 1
		_send_stats()
		_send_levels(id)
		_toast_to(id, "+ %s   (%s)" % [a.title, a.kind], a.color)
		return
	if !UPGRADES.has(key): return
	var price := upgrade_price(s, key)
	if price < 0 or int(s.money) < price: return
	s.money = int(s.money) - price
	s[key] = int(s.get(key, 0)) + 1
	_send_stats()
	_send_levels(id)
	if key == "mag": p.receive_ammo.rpc_id(1 if id < 0 else id, 1.0)   # fill up the bigger pockets
	var info: Dictionary = UPGRADES[key]
	_toast_to(id, "+ %s   (%d/%d)" % [info.title, s[key], info.max], info.color)


## Server: a toast on one player's screen (nothing for bots).
func _toast_to(id: int, text: String, color: Color) -> void:
	if id == multiplayer.get_unique_id(): _toast(text, color)
	elif id > 0 and id in multiplayer.get_peers(): _toast.rpc_id(id, text, color)


# --- Mystery chest --------------------------------------------------------------------------------

## The chest brushes from the map (every FuncGodotMap node with "func_chest" in its name, e.g.
## entity_1_func_chest). Each gets collision if FuncGodot built none, a sign and a glow.
## All chests are the same: the price goes up per player, not per chest.
func _build_chest() -> void:
	var holder := level.get_node_or_null("FuncGodotMap")
	if holder == null: return
	var found: Array = holder.find_children("*func_chest*", "", true, false)
	if found.is_empty():
		push_warning("[waves] no func_chest in the map - rebuild FuncGodotMap in the editor to get the chests")
		return
	for chest: Node3D in found:
		var box := AABB()
		var first := true
		for m: MeshInstance3D in chest.find_children("*", "MeshInstance3D", true, false):
			var b: AABB = m.global_transform * m.get_aabb()
			box = b if first else box.merge(b)
			first = false
		if first: box = AABB(chest.global_position - Vector3(0.5, 0, 0.5), Vector3(1, 1, 1))
		var pos := box.get_center()
		pos.y = box.position.y
		_chests.append(pos)
		if chest.find_children("*", "CollisionObject3D", true, false).is_empty() and !(chest is CollisionObject3D):
			var body := StaticBody3D.new()
			body.name = "ChestBody"
			var col := CollisionShape3D.new()
			var shape := BoxShape3D.new()
			shape.size = box.size
			col.shape = shape
			body.add_child(col)
			add_child(body)
			body.global_position = box.get_center()
		if level.get("is_dedicated_server"): continue
		var chest_sign := Label3D.new()
		chest_sign.text = "MYSTERY CHEST\n[F]"
		chest_sign.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		chest_sign.font_size = 52
		chest_sign.pixel_size = 0.005
		chest_sign.outline_size = 12
		chest_sign.modulate = Color(1.0, 0.8, 0.3)
		add_child(chest_sign)
		chest_sign.global_position = Vector3(pos.x, box.end.y + 0.5, pos.z)
		var glow := OmniLight3D.new()
		glow.light_color = Color(1.0, 0.75, 0.3)
		glow.light_energy = 0.8
		glow.omni_range = 3.0
		add_child(glow)
		glow.global_position = Vector3(pos.x, box.end.y + 0.3, pos.z)


## Index of the chest this player stands at, or -1.
func _chest_near(p: Node3D, extra := 0.0) -> int:
	for i in _chests.size():
		var off: Vector3 = p.global_position - _chests[i]
		if Vector2(off.x, off.z).length() <= CHEST_RANGE + extra and absf(off.y) < 2.5: return i
	return -1


## What the next chest costs this player.
func chest_price(s: Dictionary) -> int:
	return CHEST_PRICE + CHEST_PRICE_STEP * int(s.get("chests", 0))


## Player -> server: open the chest. Server: checks, takes the money and rolls (CHEST_ODDS).
## An extra the player already has (or Dual Wield for the Outlaw) turns into a status upgrade;
## if there's nothing left to win at all, the money comes back.
@rpc("any_peer", "call_local", "reliable")
func _request_chest() -> void:
	if !multiplayer.is_server(): return
	var id := multiplayer.get_remote_sender_id()
	if id == 0: id = multiplayer.get_unique_id()
	var p = level.get_node_or_null(str(id))
	if p == null or p.is_dead or !stats.has(id): return
	var chest_i := _chest_near(p, 1.0)
	if chest_i < 0: return
	var s: Dictionary = stats[id]
	var price := chest_price(s)
	if int(s.money) < price: return
	var roll := randf()
	var pick := "status"
	for k in CHEST_ODDS:
		roll -= float(CHEST_ODDS[k])
		if roll <= 0.0:
			pick = k
			break
	if pick != "status" and (int(s.get("x_" + pick, 0)) > 0 or (pick == "dual" and class_of(p) == "Gunslinger")):
		pick = "status"
	var open_status: Array = UPGRADES.keys().filter(func(k): return int(s.get(k, 0)) < int(UPGRADES[k].max))
	if pick == "status" and open_status.is_empty():
		var extras_left: Array = EXTRAS.keys().filter(func(k): return int(s.get("x_" + k, 0)) == 0 and !(k == "dual" and class_of(p) == "Gunslinger"))
		if extras_left.is_empty():
			_toast_to(id, "Nothing left to win in the chest!", Color(0.8, 0.8, 0.8))
			return
		pick = extras_left.pick_random()
	s.money = int(s.money) - price
	s.chests = int(s.get("chests", 0)) + 1
	var text := ""
	var color := Color.WHITE
	if pick == "status":
		var k: String = open_status.pick_random()
		s[k] = int(s.get(k, 0)) + 1
		text = "CHEST:  + %s   (%d/%d)" % [UPGRADES[k].title, s[k], UPGRADES[k].max]
		color = UPGRADES[k].color
		if k == "mag": p.receive_ammo.rpc_id(p.get_multiplayer_authority(), 1.0)
	else:
		s["x_" + pick] = 1
		text = "CHEST:  %s!   (%s)" % [EXTRAS[pick].title, EXTRAS[pick].rarity.to_lower()]
		color = EXTRAS[pick].color
	_send_stats()
	_send_levels(id)
	_toast_to(id, text, color)
	_to_all("_chest_fx", [chest_i, pick != "status"])


## Everyone: the chest flashes (golden, or purple-pink for a rare win) and throws sparks.
@rpc("authority", "call_local", "reliable")
func _chest_fx(chest_i: int, rare: bool) -> void:
	if level.get("is_dedicated_server") or chest_i < 0 or chest_i >= _chests.size(): return
	var chest_pos: Vector3 = _chests[chest_i]
	var col := Color(1.0, 0.4, 1.0) if rare else Color(1.0, 0.8, 0.3)
	var flash := OmniLight3D.new()
	flash.light_color = col
	flash.light_energy = 6.0
	flash.omni_range = 6.0
	add_child(flash)
	flash.global_position = chest_pos + Vector3.UP * 1.2
	var parts := CPUParticles3D.new()
	parts.one_shot = true
	parts.amount = 40
	parts.lifetime = 1.0
	parts.explosiveness = 0.9
	parts.direction = Vector3.UP
	parts.spread = 40.0
	parts.initial_velocity_min = 3.0
	parts.initial_velocity_max = 6.0
	parts.gravity = Vector3(0, -9, 0)
	var pm := SphereMesh.new()
	pm.radius = 0.04
	pm.height = 0.08
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = col
	pm.material = mat
	parts.mesh = pm
	add_child(parts)
	parts.global_position = chest_pos + Vector3.UP * 0.8
	parts.emitting = true
	var tw := flash.create_tween()
	tw.tween_property(flash, "light_energy", 0.0, 0.8)
	tw.tween_interval(0.6)
	tw.tween_callback(flash.queue_free)
	tw.tween_callback(parts.queue_free)


@rpc("authority", "call_local", "reliable")
func _toast(text: String, color: Color) -> void:
	if _hud_toast == null: return
	_hud_toast.text = text
	_hud_toast.add_theme_color_override("font_color", color)
	_hud_toast.modulate.a = 1.0
	var tw := _hud_toast.create_tween()
	tw.tween_interval(1.8)
	tw.tween_property(_hud_toast, "modulate:a", 0.0, 0.5)


func _fresh_stats(player_name: String) -> Dictionary:
	return {name = player_name, money = START_MONEY, kills = 0, mag = 0, reload = 0, rate = 0, damage = 0, speed = 0, chests = 0}


## What the player's body needs to know: status levels + owned class abilities ("ab_*") and
## extras ("x_*").
func _levels_of(s: Dictionary) -> Dictionary:
	var out := {}
	for k in UPGRADES: out[k] = int(s.get(k, 0))
	for k in s:
		if String(k).begins_with("ab_") or String(k).begins_with("x_"): out[k] = int(s[k])
	return out


## "Medic", "Bomber", "Sheriff" or "Gunslinger" (the class script's class_name).
static func class_of(p: Node) -> String:
	var sc = p.get_script() if p else null
	return String(sc.get_global_name()) if sc else ""


## Has player `id` bought / won this ("ab_charge", "x_crit", ...)?
func has_perk(id: int, key: String) -> bool:
	return int(stats.get(id, {}).get(key, 0)) > 0


## Server: tells the owner of player `id` to put its current upgrades on the body.
func _send_levels(id: int) -> void:
	var s: Dictionary = stats.get(id, {})
	if s.is_empty(): return
	var owner_peer := 1 if id < 0 else id
	_apply_levels_rpc.rpc_id(owner_peer, id, _levels_of(s))


func _apply_levels_later(id: int) -> void:
	await get_tree().process_frame
	_send_levels(id)


## Owner of the player: weapons fire, reload and count ammo on their own peer in this game, so
## that's where the numbers must change.
@rpc("authority", "call_local", "reliable")
func _apply_levels_rpc(id: int, levels: Dictionary) -> void:
	var p = level.get_node_or_null(str(id))
	if p: _apply_levels(p, levels)


## Rescales every weapon of the player from its original values (kept in meta), so applying
## the same levels twice changes nothing and level 0 puts the weapon back to normal.
func _apply_levels(p: Node, levels: Dictionary) -> void:
	var wm = p.get("weapon_manager")
	if wm == null: return
	var mag := int(levels.get("mag", 0))
	var reload_mult := 1.0 / (1.0 + RELOAD_STEP * int(levels.get("reload", 0)))
	var rate_mult := 1.0 / (1.0 + RATE_STEP * int(levels.get("rate", 0)))
	var cls := class_of(p)
	# Dual wield (chest): a second copy of every gun in the other hand - shots alternate, so 2x
	# fire rate and 2x magazine. The Outlaw already has two revolvers, so not for him.
	var dual := int(levels.get("x_dual", 0)) > 0 and cls != "Gunslinger"
	var blast := 1.5 if int(levels.get("ab_big_blast", 0)) > 0 else 1.0
	for w in wm.weapons:
		if !is_instance_valid(w): continue
		var gun := _is_plain_var(w, "damage_per_pellet")   # hitscan guns (not melee, dynamite, syringe)
		var w_dual := dual and gun
		_scale_stat(w, "fire_cooldown", rate_mult * (0.5 if w_dual else 1.0))
		_scale_stat(w, "reload_time", reload_mult)
		_scale_stat(w, "dart_reload_time", reload_mult)
		_scale_stat(w, "explosion_radius", blast)
		for prop in ["mag_size", "reserve_ammo", "dart_mag", "dart_reserve"]:
			if !_is_plain_var(w, prop): continue
			var base := int(_base_of(w, prop))
			var v := base + maxi(mag, ceili(base * MAG_STEP * mag)) if mag > 0 else base
			if w_dual and prop == "mag_size": v *= 2
			w.set(prop, v)
		_set_dual_viewmodel(w, w_dual)
	# Damage and speed: the player's permanent multipliers (a running boost multiplies on top).
	p.base_damage_multiplier = 1.0 + DAMAGE_STEP * int(levels.get("damage", 0))
	p.base_speed_multiplier = 1.0 + SPEED_STEP * int(levels.get("speed", 0))
	if float(p.get("_boost_left")) <= 0.0:
		p.damage_multiplier = p.base_damage_multiplier
		p.speed_multiplier = p.base_speed_multiplier
	p.crit_chance = CRIT_CHANCE if int(levels.get("x_crit", 0)) > 0 else 0.0
	p.explosion_damage_taken = 0.3 if int(levels.get("ab_blast_resist", 0)) > 0 else 1.0
	if _is_plain_var(p, "death_blast_radius"): _scale_stat(p, "death_blast_radius", blast)


## Dual wield looks: a mirrored copy of the gun's first-person model on the left, added as a
## child of the gun model so it moves, kicks and hides together with it. (Other players still
## see one gun in your hands.)
func _set_dual_viewmodel(w: Node, on: bool) -> void:
	var vm = w.get("viewmodel")
	if !(vm is Node3D): return
	var copy: Node3D = vm.get_node_or_null("DualCopy")
	if !on:
		if copy: copy.queue_free()
		return
	if copy: return
	copy = vm.duplicate(0)   # just the nodes and their looks, no scripts or signals
	copy.name = "DualCopy"
	for c in copy.find_children("*", "GPUParticles3D", true, false): c.queue_free()
	# Mirror across the camera's middle: (mirror x) in camera space, expressed under the gun.
	var rest: Transform3D = vm.transform
	var mirror := Transform3D(Basis.from_scale(Vector3(-1, 1, 1)), Vector3.ZERO)
	copy.transform = rest.affine_inverse() * mirror * rest
	vm.add_child(copy)


func _scale_stat(w: Object, prop: String, mult: float) -> void:
	if _is_plain_var(w, prop): w.set(prop, float(_base_of(w, prop)) * mult)


func _base_of(w: Object, prop: String) -> Variant:
	var key := "wave_base_" + prop
	if !w.has_meta(key): w.set_meta(key, w.get(prop))
	return w.get_meta(key)


## True for a real stored variable (not a read-only "get:" property like the syringe's mag_size).
func _is_plain_var(w: Object, prop: String) -> bool:
	for d in w.get_property_list():
		if d.name == prop: return (d.usage & PROPERTY_USAGE_STORAGE) != 0
	return false


# --- HUD ------------------------------------------------------------------------------------------

func _build_hud() -> void:
	_hud = CanvasLayer.new()
	_hud.name = "WaveHUD"
	_hud.layer = 5
	add_child(_hud)
	_hud_wave = _label(48, Control.PRESET_CENTER_TOP, Vector2(0, 14))
	_hud_sub = _label(22, Control.PRESET_CENTER_TOP, Vector2(0, 74))
	_hud_money = _label(40, Control.PRESET_TOP_RIGHT, Vector2(-24, 16), HORIZONTAL_ALIGNMENT_RIGHT)
	_hud_money.add_theme_color_override("font_color", Color(1, 0.85, 0.3))
	_hud_team = _label(18, Control.PRESET_TOP_LEFT, Vector2(24, 120), HORIZONTAL_ALIGNMENT_LEFT)
	_hud_prompt = _label(26, Control.PRESET_CENTER, Vector2(0, 90))
	_hud_toast = _label(24, Control.PRESET_CENTER, Vector2(0, 130))
	_hud_toast.modulate.a = 0.0
	_hud_banner = _label(64, Control.PRESET_CENTER, Vector2(0, -160))
	_hud_banner.modulate.a = 0.0
	_hud_down = _label(30, Control.PRESET_CENTER, Vector2(0, -60))
	_hud_down.add_theme_color_override("font_color", Color(1, 0.45, 0.4))
	_hud_powers = _label(18, Control.PRESET_TOP_LEFT, Vector2(24, 240), HORIZONTAL_ALIGNMENT_LEFT)


func _label(size: int, preset: int, offset: Vector2, align := HORIZONTAL_ALIGNMENT_CENTER) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_constant_override("outline_size", maxi(int(size / 5.0), 4))
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	l.horizontal_alignment = align
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.add_child(l)
	l.set_anchors_and_offsets_preset(preset)
	l.grow_horizontal = Control.GROW_DIRECTION_BOTH if align == HORIZONTAL_ALIGNMENT_CENTER else (Control.GROW_DIRECTION_BEGIN if align == HORIZONTAL_ALIGNMENT_RIGHT else Control.GROW_DIRECTION_END)
	l.position += offset
	l.pivot_offset = Vector2(0, size * 0.6)
	return l


func _update_hud() -> void:
	if _hud == null: return
	match state:
		"intermission":
			_hud_wave.text = "GET READY" if wave == 0 else "WAVE %d CLEARED" % wave
			_hud_sub.text = "Wave %d starts in %d   -   pool your money to open doors" % [wave + 1, ceili(state_left)]
		"wave":
			_hud_wave.text = "WAVE %d" % wave
			_hud_sub.text = "Zombies left: %d" % remaining
		"overrun":
			_hud_wave.text = "OVERRUN"
			_hud_sub.text = "Restarting in %d" % ceili(state_left)
	var me := _me()
	var my_stats: Dictionary = stats.get(me.combat_id, {}) if me else {}
	_hud_money.text = "$%d" % int(my_stats.get("money", 0))
	_hud_down.text = "YOU'RE DOWN - back when the wave is cleared" if me and me.is_dead and state == "wave" else ""
	# Small team list: name, money, kills.
	var lines := PackedStringArray()
	for id in stats:
		var s: Dictionary = stats[id]
		var p = level.get_node_or_null(str(id))
		var dead := " (down)" if p and p.is_dead else ""
		lines.append("%s%s   $%d   %d kills" % [s.name, dead, s.money, s.kills])
	_hud_team.text = "\n".join(lines)
	# Your upgrades.
	var pl := PackedStringArray()
	for k in UPGRADES:
		var lv := int(my_stats.get(k, 0))
		if lv > 0: pl.append("%s  %d/%d" % [UPGRADES[k].title, lv, UPGRADES[k].max])
	var me_p := _me()
	for a in CLASS_ABILITIES.get(class_of(me_p), []):
		if int(my_stats.get("ab_" + a.key, 0)) > 0: pl.append(a.title)
	for k in EXTRAS:
		if int(my_stats.get("x_" + k, 0)) > 0: pl.append("%s  (%s)" % [EXTRAS[k].title, EXTRAS[k].rarity.to_lower()])
	_hud_powers.text = ("UPGRADES\n" + "\n".join(pl)) if !pl.is_empty() else ""
	if _menu: _refresh_menu()   # money and levels change while it's open


func _me() -> Node:
	if _local_player and is_instance_valid(_local_player) and _local_player.is_inside_tree():
		return _local_player
	return null


# --- Helpers ----------------------------------------------------------------------------------

func _read_named_markers(holder_name: String) -> Array:
	var holder := level.get_node_or_null(holder_name)
	if holder == null: return []
	return holder.get_children().filter(func(m): return m is Node3D).map(func(m): return {name = String(m.name), pos = m.global_position})


func _read_markers(holder_name: String) -> Array:
	var holder := level.get_node_or_null(holder_name)
	if holder == null: return []
	return holder.get_children().filter(func(m): return m is Node3D).map(func(m): return m.global_position)


## "interact" (F) is created in code if the project doesn't have it, like call_medic.
func _ensure_interact_action() -> void:
	if InputMap.has_action("interact"): return
	InputMap.add_action("interact")
	var ev := InputEventKey.new()
	ev.physical_keycode = KEY_F
	InputMap.action_add_event("interact", ev)

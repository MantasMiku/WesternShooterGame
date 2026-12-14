extends Node3D
## The level script: the test arena AND all of the multiplayer "glue" for a match.
##
## This script sits on the root node of Levels/multiplayer_test_scene.tscn. It does not move
## players or deal damage itself (that is player_controller.gd and the class scripts). Its job is:
##  - starting the network: hosting (listen server), joining (client) or running a dedicated server,
##  - spawning / removing player bodies through the MultiplayerSpawner node,
##  - picking spawn points, switching class, adding/removing bots,
##  - ammo boxes dropped by dead players,
##  - baking the navigation mesh the bots walk on,
##  - advertising the server (UDP query answers + heartbeats to the master server),
##  - going back to the main menu when the match ends or the connection is lost,
##  - HOST MIGRATION: if the host leaves, another player takes over the match (see the
##    "Host migration" section near the end).
##
## WHICH PEER RUNS WHAT: this script runs on every peer (the server and each client), but most
## of the important decisions are made only on the server (peer id 1). Clients mostly just
## *ask* the server for things with RPCs (spawn me, change my class, drop ammo here) and the
## server answers by spawning / removing nodes, which the MultiplayerSpawner copies to everyone.
## Functions are labelled "Server only", "Client" or "Everyone" below.
##
## Three ways to start:
##  1. From the main menu (Scenes/UI/main_menu.tscn) - it fills `start_config` before adding this scene.
##  2. Running this scene directly - the old in-scene Host/Join menu still works (Team vs Team).
##  3. As a dedicated server (no player for the server itself, like TF2):
##       WesternShooter.exe --headless -- --server --mode=deathmatch --port=9999 [--name="Taco's DM"]
##         [--master=http://127.0.0.1:8910] [--submode="Capture the Point"] [--quit-when-empty=300]
##     It registers itself with the master server so it shows up in the server browser / Quick Play.
##     The match keeps running when any player leaves.
##     Bots: --bots=4 [--bot-difficulty=easy|normal|hard]
##     (Everything after the lone "--" is a "user argument": Godot ignores it and passes it to us,
##     see _parse_user_args().)

# --- Nodes from the scene ---------------------------------------------------------------------
# @onready means "look these up when the node is ready", i.e. after the scene tree is built.
# A "%Name" path means a node marked "Access as Unique Name" in the editor, found anywhere in the scene.

## The old in-scene Host/Join menu (only used when this scene is run directly from the editor).
@onready var mainMenu = $CanvasLayer/MainMenu
## Text box for the address to join in the old in-scene menu.
@onready var addressEntry = $CanvasLayer/MainMenu/MarginContainer/VBoxContainer/AddressEntry
## Class dropdown in the old in-scene menu (index = position in CLASS_SCENES).
@onready var classSelect: OptionButton = %ClassSelect
## Team dropdown in the old in-scene menu (0 = Red, 1 = Blue).
@onready var teamSelect: OptionButton = %TeamSelect
@onready var hud = $CanvasLayer/HUD   # Scenes/UI/hud.tscn
@onready var pause_menu = $CanvasLayer/PauseMenu   # Scenes/UI/pause_menu.tscn (Esc)
## The MultiplayerSpawner node. When the SERVER spawns a player through it, it automatically
## creates the same player on every client (also on clients that join later), and removes it
## everywhere when the server frees it. Its spawn_path points at this level node, so players
## become direct children of the level, named after their peer id ("1", "2754812", "-3"...).
@onready var spawner: MultiplayerSpawner = $MultiplayerSpawner

## Where we go back to when the match ends or the connection is lost.
const PLAYER_BLOCKER_LAYER := 1 << 5   # see player_controller.gd
const MAIN_MENU_SCENE := "res://Scenes/UI/main_menu.tscn"
# Helper scripts loaded as constants so we can call their static functions / create them with .new().
const NetConfig = preload("res://Scripts/Network/net_config.gd")
const ServerQuery = preload("res://Scripts/Network/server_query.gd")
## Picks the level scene for each mode (Scripts/Global/level_scenes.gd).
const LevelScenes = preload("res://Scripts/Global/level_scenes.gd")

## Map name shown in the server browser. Set it per level scene in the Inspector (root node).
@export var map_name := "Test Arena"
## Mode used by the old in-scene Host button, i.e. when you press F6 on this level in the editor.
## (Games started from the main menu or a dedicated server use their own mode instead.)
@export_enum("team_vs_team", "deathmatch", "wave_survival") var direct_run_mode := "team_vs_team"
const GameSettings = preload("res://Scripts/Global/game_settings.gd")
## Modes with rules. Each is a node added to the level (same name on every peer so RPCs line up).
## (An RPC is sent to "the node at this path" on the other computer, so the game mode node must
## be called "GameMode" and live under the level on the server and on every client.)
const GAME_MODE_SCRIPTS := {
	"deathmatch": preload("res://Scripts/GameModes/deathmatch.gd"),
	# Capture the Point: capture logic, team clocks, rounds, HUD (team_vs_team.gd).
	"team_vs_team": preload("res://Scripts/GameModes/team_vs_team.gd"),
	# Wave Survival: zombie waves, money, shop level-ups (wave_survival.gd, extends team_basic.gd).
	"wave_survival": preload("res://Scripts/GameModes/wave_survival.gd"),
}
## Spawns come from the Marker3D children of SpawnPoints/FFA, SpawnPoints/Red and
## SpawnPoints/Blue in the level (move them in the editor when the map changes).
## These are only fallbacks for a level without them.
## DM_SPAWN_AREA: a square on the ground (x, z from -10 to 10) to pick random free-for-all spawns in.
const DM_SPAWN_AREA := Rect2(-10, -10, 20, 20)
const BotBrain = preload("res://Scripts/AI/bot_brain.gd")
## Names given to bots (" [BOT]" is added). If all are taken, bots are called "Bot <n> [BOT]".
const BOT_NAMES := ["Jesse", "Calamity", "Wyatt", "Butch", "Annie", "Doc", "Bart", "Sundance", "Belle", "Kid", "Pearl", "Hoss"]
## Classes a bot can be (indexes into CLASS_SCENES; the plain "Player" class 0 is left out).
const BOT_CLASSES := [1, 2, 3, 4] # Medic, Sheriff, Bomber, Gunslinger
## Dedicated servers tell the master server "I'm still alive" this often (seconds).
## The master forgets a server after 20 s of silence, so a few missed heartbeats are fine.
const HEARTBEAT_SECONDS := 5.0
## The ammo box scene used for drops (the same pickup that is placed around the map).
const AMMO_DROP_SCENE := preload("res://Scenes/Pickups/ammo_small_pickup.tscn")
const DROP_LIFETIME := 15.0   ## Seconds a dropped ammo box stays before vanishing.
const DROP_AMOUNT := 0.35     ## Fraction of each gun's spare ammo it gives (map boxes: small 0.25, large 1.0).

## The player scene for each class.
# Index must match the class order used by the menus.
const CLASS_SCENES: Array[PackedScene] = [
	preload("res://Scenes/Player/player_controller.tscn"),
	preload("res://Scenes/Medic/medic.tscn"),
	preload("res://Scenes/Sheriff/sheriff.tscn"),
	preload("res://Scenes/Bomber/bomber.tscn"),
	preload("res://Scenes/Gunslinger/gunslinger.tscn"),
]
## Display names, same order as CLASS_SCENES.
const CLASS_NAMES := ["Player", "Medic", "Sheriff", "Bomber", "Gunslinger"]
## Team 0 = Red, team 1 = Blue.
const TEAM_NAMES := ["Red", "Blue"]
## Fallback team spawn positions if the level has no SpawnPoints/Red or SpawnPoints/Blue markers.
const TEAM_SPAWNS := [Vector3(-35, 5, 0), Vector3(35, 5, 0)]
## Names of the SpawnPoints child nodes for each team (same order as TEAM_NAMES).
const TEAM_SPAWN_GROUPS := ["Red", "Blue"]

## Game modes from the design notes. Rules (timers, capture points, waves...) are not in yet -
## for now a mode decides max players and how teams work.
## teams: "chosen" = players pick Red/Blue, "everyone" = everyone for themselves,
##        "coop" = everybody on team 0 together.
## Only modes listed in GAME_MODE_SCRIPTS have real rules (score, timer...) so far.
const MODES := {
	"team_vs_team":  {name = "Team vs Team",  max_players = 12, teams = "chosen"},   # 6 v 6
	"deathmatch":    {name = "Death Match",   max_players = 8,  teams = "everyone"}, # free-for-all
	"wave_survival": {name = "Wave Survival", max_players = 4,  teams = "coop"},     # all on one team
}
const FFA_TEAM_BASE := 100   # Death Match: each player gets their own team id (100 + peer id).

## The game port (ENet, UDP) used when nothing else is chosen.
const PORT = NetConfig.DEFAULT_GAME_PORT

var start_config := {}       ## Set by the main menu: {host, mode, sub_mode, class, team, address, port, upnp}
## Current mode key (a key of MODES). The server decides it; clients get told (see _receive_mode).
var mode := "team_vs_team"
## Extra mode variant text, e.g. "Capture the Point". Only shown in menus for now.
var sub_mode := ""
## Name shown in the server browser.
var server_name := ""
## True when this game is a dedicated server (no local player, no HUD, no window with --headless).
var is_dedicated_server := false
var _server_port := PORT
var _server_id := ""            # random id so the browser/master can tell servers apart
var _master_url := ""           # dedicated servers check in here
var _heartbeat_left := 0.0      # seconds until the next heartbeat
var _heartbeat_http: HTTPRequest   # node that sends heartbeats (only on dedicated servers)
var _quit_when_empty := 0.0     # seconds; 0 = never
var _empty_for := 0.0           # how long the server has had no players
## The ENet network connection. ENet is a library that sends game messages over UDP and can make
## some of them "reliable" (resent until they arrive). The same object is used for hosting
## (create_server) and joining (create_client), then handed to Godot's `multiplayer` API.
var enet_peer := ENetMultiplayerPeer.new()
# What the local player picked in the menu, remembered until the server lets us spawn.
var _local_class := 0
var _local_team := 0
var _address := ""              # the address we joined (for messages and the pause menu)
var _join_port := PORT
var _local_name := "Player"
var game_mode: Node = null      ## Rules for the current mode (null if the mode has none yet)
var bot_difficulty := 1         ## 0 easy, 1 normal, 2 hard
var _bot_seq := 0               # counts bots ever added; bot n gets id -n
var _drop_seq := 0              # counts ammo drops so each one gets a unique node name
var _drops := {}   # server: drop name -> position (so late joiners see existing drops)

# --- Host migration (see the "Host migration" section near the end) ---
## How often the server sends everyone the "who takes over + copy of the match" message.
const MIGRATION_INFO_SECONDS := 0.5
## How long to wait for a connection to a new host before trying the next address / player.
const MIGRATION_ATTEMPT_SECONDS := 3.5
## Joining: give up after this many seconds without an answer (ENet alone waits about 30 s,
## which looks like the game froze on a grey screen).
const JOIN_TIMEOUT_SECONDS := 10.0
var _migration_left := 0.0      # server: countdown to the next migration info message
var _join_order: Array = []     # server: human client ids in the order they joined (= takeover order)
var _peer_addrs := {}           # server: client id -> the LAN addresses that client reported
var _old_ids := {}              # server after a migration: new id -> the id that player had before
var _migrated_stats := {}       # server after a migration: old id -> scoreboard line to give back
var _mig_candidates: Array = [] # client: who takes over if the host goes, in order [{id, name, addrs}]
var _mig_snapshot := {}         # client: the latest copy of the match from the server
var _my_id := 0                 # client: our peer id on the current server
var _leaving := false           # we're leaving on purpose (no migration for us)
var _used_upnp := false         # server: the host asked for UPnP (the new host will too)
var _migrating := false         # this level was started to take over / rejoin after a host left
var _attempt := 0               # counts connection attempts, so a stale timer can't cancel a newer one
var _mig_label: Label           # "HOST LEFT..." text on screen while migrating
var _pending_state := {}        # after a migration: where/how our own player was, put back once it spawns
var _my_last_state := {}        # client: our own player's state, refreshed 10x a second (see _process)
var _my_state_left := 0.0


## Every level's root node gets the SAME name on every computer. RPCs and the spawner find nodes
## by path ("/root/Level/1", "/root/Level/GameMode"...), so if the host runs team_vs_team.tscn
## (root "TeamVsTeam") and a client opened wave_survival.tscn (root "WaveSurvival") - e.g.
## joining from the browser with another mode card selected - nothing would arrive, not even
## _receive_mode, and the client would sit on a grey screen with only the HUD.
## With one shared name, _receive_mode gets through and loads the right level (_rejoin_in_level).
const LEVEL_NODE_NAME := "Level"

func _enter_tree() -> void:
	name = LEVEL_NODE_NAME


## Everyone. Connects signals, then decides how to start (dedicated server / menu config / old menu).
func _ready() -> void:
	# Every peer must use the same spawn function, so set it before any spawning happens.
	# (With a custom spawn_function the spawner doesn't send the whole node over the network,
	# only the small Dictionary given to spawner.spawn(); each peer then builds the player
	# itself from that data with _spawn_player.)
	spawner.spawn_function = _spawn_player
	# Client-side signals: the server went away, or we never managed to connect.
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	multiplayer.connection_failed.connect(_on_connection_failed)
	# Buttons in the Esc menu.
	pause_menu.leave_requested.connect(leave_match)
	pause_menu.add_bot_requested.connect(func(): add_bot(); _update_pause_bot_info())
	pause_menu.remove_bot_requested.connect(func(): remove_bot(); _update_pause_bot_info())
	pause_menu.bot_difficulty_changed.connect(set_bot_difficulty)
	pause_menu.class_change_requested.connect(request_class_change)

	var args := _parse_user_args()
	if args.has("server"):
		_start_dedicated_server(args)
	elif !start_config.is_empty():
		# Started from the main menu: hide the old test menu and host/join right away.
		mainMenu.hide()
		var c := start_config
		_local_name = str(c.get("name", GameSettings.get_value("player_name")))
		if c.has("migration"):
			_begin_migration()
		elif c.get("host", false):
			sub_mode = c.get("sub_mode", "")
			host_game(c["mode"], c["class"], c["team"], c.get("upnp", false), int(c.get("host_port", PORT)))
		else:
			join_game(c["address"], c["class"], c["team"], int(c.get("port", PORT)))
	# Otherwise the scene was run directly: the old in-scene menu stays visible and waits for a click.


# The "quit" input action closes the whole game straight away.
func _unhandled_input(_event: InputEvent):
	if Input.is_action_just_pressed("quit"):
		get_tree().quit()


# --- Starting / joining ------------------------------------------------------------

## Listen server: this game is both the server and a player (the match ends if you leave).
## The host is always peer id 1 - in Godot the server is ALWAYS peer 1, and every client gets a
## random id when it connects. Called from _ready (main menu) or the old in-scene Host button.
func host_game(p_mode: String, class_index: int, team: int, use_upnp := false, port := PORT) -> bool:
	mode = p_mode if MODES.has(p_mode) else "team_vs_team"
	_local_class = class_index
	_local_team = team
	_used_upnp = use_upnp
	# The host takes one of the player slots itself.
	# (create_server's second argument is how many CLIENTS may connect. One extra slot: when the
	# game is full, the next person still gets in long enough to be told so - see _on_peer_connected.)
	var err := enet_peer.create_server(port, MODES[mode].max_players)
	var wanted_port := port
	if err != OK and !_migrating:
		# Port taken (e.g. another copy of the game on this PC is already hosting): try the next
		# ports in the game's range. LAN browsing scans that whole range, so players still find it.
		# (Not during a host migration: the other players are about to connect to the old port.)
		for p in range(port + 1, NetConfig.GAME_PORT_MAX + 1):
			enet_peer = ENetMultiplayerPeer.new()
			err = enet_peer.create_server(p, MODES[mode].max_players)
			if err == OK:
				port = p
				break
	if err != OK:
		if !_migrating: _back_to_menu("Could not host: ports %d-%d are all in use." % [wanted_port, NetConfig.GAME_PORT_MAX])
		return false
	if port != wanted_port:
		_show_migration_text("Port %d was busy - hosting on port %d instead." % [wanted_port, port])
		_hide_migration_text_later()
	# From now on RPCs and the spawner go through this ENet connection.
	multiplayer.multiplayer_peer = enet_peer
	# Server-only signals: someone joined / someone left.
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(remove_player)
	mainMenu.hide()
	hud.show()
	server_name = "%s's game" % _local_name
	# The game mode must exist before the first player is added, so it can register them.
	_ensure_game_mode()
	_start_server_services(port)   # LAN players can find this game in the browser
	_setup_navigation()   # bots need it; only the server runs bots
	if _migrating:
		# Taking over from a host who left: put the match back the way it was (scores, timers,
		# capture point, waves...) BEFORE anyone spawns, so each returning player gets their line back.
		_restore_snapshot(start_config.migration.snapshot)
		_old_ids[1] = int(start_config.migration.my_old_id)
	# Spawn our own player. multiplayer.get_unique_id() is 1 here because we are the server.
	add_player(multiplayer.get_unique_id(), class_index, team, _local_name)
	if _migrating:
		_restore_bots(start_config.migration.snapshot)
	else:
		bot_difficulty = int(start_config.get("bot_difficulty", 1))
		for i in int(start_config.get("bots", 0)): add_bot()
	if use_upnp:
		upnp_setup(port)
	return true


## Client: connect to a server. Nothing spawns yet - connecting takes a moment, and then the
## server sends us the mode (_receive_mode), and only after that we ask to be spawned.
func join_game(address: String, class_index: int, team: int, port: int = PORT) -> void:
	_local_class = class_index
	_local_team = team
	_address = address.strip_edges() if !address.strip_edges().is_empty() else "localhost"
	_join_port = port
	# create_client only STARTS connecting; success or failure arrives later as a signal
	# (connected_to_server / connection_failed). An error here means e.g. a bad address.
	var err := enet_peer.create_client(_address, port)
	if err != OK:
		if _migrating: _migration_step()
		else: _back_to_menu("Could not connect to %s." % _address)
		return
	multiplayer.multiplayer_peer = enet_peer
	if !multiplayer.connected_to_server.is_connected(_on_connected_to_server):
		multiplayer.connected_to_server.connect(_on_connected_to_server, CONNECT_ONE_SHOT)
	mainMenu.hide()
	hud.show()
	if !_migrating:
		# A normal join: say what's happening, and don't wait forever for a server that isn't there.
		_show_migration_text("Connecting to %s..." % _address)
		get_tree().create_timer(JOIN_TIMEOUT_SECONDS).timeout.connect(_on_join_timeout.bind(_attempt))


# No answer from the server in time (wrong address, server not running, blocked by a firewall).
func _on_join_timeout(attempt: int) -> void:
	if attempt != _attempt or _migrating or !is_inside_tree(): return   # connected (or moved on) meanwhile
	enet_peer.close()
	multiplayer.multiplayer_peer = null
	_back_to_menu("Could not connect to %s:%d - no answer from the server." % [_address, _join_port])


## Dedicated server: no local player, no HUD. Keeps the match alive no matter who leaves.
## Reads its settings from the command line arguments (see the list at the top of the file).
## Usually started by hand on a server PC, or by the master server's --spawn option.
func _start_dedicated_server(args: Dictionary) -> void:
	is_dedicated_server = true
	mode = args.get("mode", "team_vs_team")
	if !MODES.has(mode): mode = "team_vs_team"
	sub_mode = args.get("submode", "Capture the Point" if mode == "team_vs_team" else "")
	server_name = args.get("name", "%s server" % MODES[mode].name)
	_master_url = str(args.get("master", NetConfig.DEFAULT_MASTER_URL)).trim_suffix("/")
	_quit_when_empty = float(args.get("quit-when-empty", "0"))
	var port := int(args.get("port", PORT))
	# No local player here, so every slot is free for clients (+1 to tell an extra joiner it's full).
	var err := enet_peer.create_server(port, MODES[mode].max_players + 1)
	if err != OK:
		push_error("Dedicated server could not start on port %d (error %d)" % [port, err])
		get_tree().quit(1)   # exit code 1 = "failed", useful for scripts / the master server
		return
	multiplayer.multiplayer_peer = enet_peer
	# Two handlers on the same signal: one just logs to the console, the other does the work.
	multiplayer.peer_connected.connect(func(id): print("[server] peer %d connected" % id))
	multiplayer.peer_connected.connect(_on_peer_connected)
	_ensure_game_mode()
	multiplayer.peer_disconnected.connect(func(id): print("[server] peer %d left" % id); remove_player(id))
	mainMenu.hide()
	hud.hide()
	_start_server_services(port)
	# "easy"/"normal"/"hard" -> 0/1/2 (find() gives -1 for anything else, then we use normal).
	bot_difficulty = ["easy", "normal", "hard"].find(str(args.get("bot-difficulty", "normal")))
	if bot_difficulty < 0: bot_difficulty = 1
	_setup_navigation()
	for i in int(args.get("bots", "0")): add_bot()
	print("[server] Dedicated server running - mode: %s, port: %d, max players: %d" % [MODES[mode].name, port, MODES[mode].max_players])


# Old in-scene menu (when this scene is run directly).
# These are connected to the Host/Join buttons in the .tscn file.
func _on_host_button_pressed() -> void:
	host_game(direct_run_mode, classSelect.selected, teamSelect.selected)

func _on_join_button_pressed() -> void:
	join_game(addressEntry.text, classSelect.selected, teamSelect.selected)


# Client: the connection to the server is open.
func _on_connected_to_server() -> void:
	# Notice a host that crashed (no goodbye message) within 3-8 s instead of ENet's default 30 s,
	# so host migration starts quickly. (Arguments: RTT factor, minimum ms, maximum ms.)
	var server_peer := enet_peer.get_peer(1)
	if server_peer: server_peer.set_timeout(32, 3000, 8000)
	_attempt += 1   # a migration attempt timer still running must not cancel this connection
	# Then wait for the server to tell us the mode (_receive_mode), and ask to spawn.


# Server: a new peer connected -> tell it which mode we're playing first, so it can set up the
# mode's rules/HUD before anything else arrives.
# Order matters: the client must create its own "GameMode" node (same name as ours) BEFORE its
# player exists, otherwise the game mode's RPCs and the HUD binding would have nothing to land on.
# That's why the client only asks to spawn from inside _receive_mode.
func _on_peer_connected(id: int) -> void:
	# Full? Then say so and disconnect them, instead of ENet silently ignoring them (which looks
	# like the server isn't there). Bots don't count: they make room for people (see _trim_bots).
	var people := multiplayer.get_peers().size() + (0 if is_dedicated_server else 1)
	if people > MODES[mode].max_players:
		_refuse.rpc_id(id, "The server is full (%d/%d players)." % [MODES[mode].max_players, MODES[mode].max_players])
		get_tree().create_timer(0.5).timeout.connect(_drop_peer.bind(id))   # time for the message to arrive
		return
	# rpc_id(id, ...) = call this function on that one peer only.
	_receive_mode.rpc_id(id, mode, sub_mode)
	# Ammo boxes aren't made by the spawner, so send the newcomer the ones already lying around.
	for drop_name in _drops:
		_spawn_drop.rpc_id(id, drop_name, _drops[drop_name])


func _drop_peer(id: int) -> void:
	if multiplayer.multiplayer_peer != null and multiplayer.get_peers().has(id): enet_peer.disconnect_peer(id)


# Server -> client: "you can't join" (e.g. the game is full). Back to the menu with the reason.
@rpc("authority", "reliable")
func _refuse(reason: String) -> void:
	_leaving = true   # not a host that went away: no migration
	enet_peer.close()
	multiplayer.multiplayer_peer = null
	_back_to_menu(reason)


# Server -> client. "authority" means only the multiplayer authority of this node may call it
# (the level belongs to the server, peer 1), so a client can't fake it. "reliable" = ENet
# resends it until it arrives, and in order.
@rpc("authority", "reliable")
func _receive_mode(p_mode: String, p_sub_mode: String) -> void:
	mode = p_mode if MODES.has(p_mode) else "team_vs_team"
	# Each mode can have its own level scene. If we joined with the wrong one (e.g. Direct
	# Connect with a different mode card selected), load the right level and join again.
	var wanted := LevelScenes.for_mode(mode)
	if scene_file_path != "" and wanted != scene_file_path:
		_rejoin_in_level.call_deferred(wanted)
		return
	sub_mode = p_sub_mode
	_ensure_game_mode()
	_my_id = multiplayer.get_unique_id()
	# Now we're ready: ask the server (always peer 1) to spawn us with what we picked in the menu.
	# After a host migration we also say who we were before, so the new host gives our score back.
	var old_id := int(start_config.migration.my_old_id) if _migrating else 0
	request_spawn.rpc_id(1, _local_class, _local_team, _local_name, old_id)
	# Tell the server our LAN addresses, in case we're ever the one who has to take over.
	_report_addresses.rpc_id(1, _lan_addresses())
	if _migrating:
		_migrating = false
		_hide_migration_text_later()
	elif is_instance_valid(_mig_label):
		_mig_label.hide()   # the "Connecting to..." text


# Client: leave this level and join the same server again from the level scene at `path`.
# Deferred from _receive_mode, so we don't free the level in the middle of an RPC.
func _rejoin_in_level(path: String) -> void:
	# Stop listening first, so closing the connection doesn't send us back to the main menu.
	multiplayer.server_disconnected.disconnect(_on_server_disconnected)
	multiplayer.connection_failed.disconnect(_on_connection_failed)
	enet_peer.close()
	multiplayer.multiplayer_peer = null
	_swap_level(path, {
		"host": false, "mode": mode, "class": _local_class, "team": _local_team,
		"address": _address, "port": _join_port, "name": _local_name,
	})


# Replaces this level with a fresh copy of the level scene at `path`, started with `config`.
# Same scene swap as the main menu: add the new level, make it current, delete this one.
func _swap_level(path: String, config: Dictionary) -> void:
	name = "OldLevel"   # free up the shared "Level" name first, so the new level gets it
	var level = load(path).instantiate()
	level.start_config = config
	var tree := get_tree()
	tree.root.add_child(level)
	tree.current_scene = level
	queue_free()


# Client -> server: "spawn me as this class on this team".
# "any_peer" = any client is allowed to call it, so the server must not trust it blindly:
# it only runs on the server, and uses the sender's real id instead of an id sent in the message.
@rpc("any_peer", "reliable")
func request_spawn(class_index: int, team: int, player_name := "Player", old_id := 0) -> void:
	if !multiplayer.is_server(): return
	var id := multiplayer.get_remote_sender_id()
	if old_id != 0: _old_ids[id] = old_id   # came back after a host migration
	if !_join_order.has(id): _join_order.append(id)
	add_player(id, class_index, team, player_name)


# Everyone: creates the rules node for the current mode once (if the mode has rules).
# Named "GameMode" on every peer so its RPCs find each other.
func _ensure_game_mode() -> void:
	if game_mode or !GAME_MODE_SCRIPTS.has(mode): return
	game_mode = GAME_MODE_SCRIPTS[mode].new()
	game_mode.name = "GameMode"
	game_mode.level = self
	add_child(game_mode)


# --- Spawning ---------------------------------------------------------------------------

# Server only. The spawner replicates the new player (and its spawn data) to every client,
# including players who join later.
# peer_id: who controls it (the peer id for people, a negative number for bots).
# dead_for: > 0 makes the player start dead and respawn after that many seconds (class switching).
func add_player(peer_id: int, class_index: int, team: int, player_name := "Player", is_bot := false, dead_for := 0.0) -> void:
	# Never trust values that came from a client: keep them in range.
	class_index = clampi(class_index, 0, CLASS_SCENES.size() - 1)
	player_name = player_name.strip_edges().left(20)
	if player_name == "": player_name = "Player %d" % peer_id
	var spawn_pos: Vector3
	# Pick the team and spawn point depending on how this mode does teams.
	match MODES[mode].teams:
		"everyone":
			# Own team per player. Bots have negative ids, so they get a range far above any peer id.
			# (Peer ids are at most about 2.1 billion, so 3 billion + bot number can never clash.)
			team = FFA_TEAM_BASE + (peer_id if peer_id > 0 else 3_000_000_000 - peer_id)
			spawn_pos = _random_ffa_spawn()
		"coop":
			team = 0
			# Co-op levels use SpawnPoints/Players; older levels fall back to the Red spawns.
			var coop_points := get_spawn_points("Players")
			spawn_pos = coop_points.pick_random() if !coop_points.is_empty() else _team_spawn(0)
		_:
			if team < 0 or team >= TEAM_NAMES.size():
				team = _smaller_team()   # "Auto" (Quick Play / browser joins)
			spawn_pos = _team_spawn(team)

	# spawner.spawn() calls _spawn_player(data) here on the server, adds the result to the level,
	# and sends the same data to every client so they run _spawn_player too.
	var player = spawner.spawn({"peer_id": peer_id, "class": class_index, "team": team, "mode": mode, "pos": spawn_pos, "name": player_name, "bot": is_bot, "dead_for": dead_for})
	if game_mode:
		game_mode.register_player(peer_id, player_name, CLASS_NAMES[class_index])
	if is_bot:
		_attach_bot_brain(player)
	elif player.is_multiplayer_authority() and !is_dedicated_server:
		# This is the host's own player (peer 1). Clients set up their HUD in
		# _on_multiplayer_spawner_spawned instead, because that signal only fires on clients.
		_setup_local_hud(player)
	if !is_bot:
		_trim_bots()


# Runs on the server and every client with the same data, so all peers build the same player.
# Must return the node WITHOUT adding it to the tree - the spawner adds it under the level itself.
func _spawn_player(data: Dictionary) -> Node:
	mode = data.get("mode", mode)   # clients learn the server's mode from here
	var player = CLASS_SCENES[data["class"]].instantiate()
	# The node name is the peer id. player_controller.gd reads it in _enter_tree to set who
	# controls this player (its multiplayer authority), and RPCs use it to find the same node.
	player.name = str(data["peer_id"])
	player.team = data["team"]
	player.spawn_position = data["pos"]
	player.position = data["pos"]
	player.rotation.y = spawn_yaw(data["pos"])   # start facing the middle of the map
	player.player_name = data.get("name", "Player")
	player.is_bot = data.get("bot", false)
	player.start_dead_for = data.get("dead_for", 0.0)
	# Remember the class on the node, so class switching / the HUD can check it later.
	player.set_meta("class_index", data["class"])
	return player


## Which way (yaw, radians) a player spawning at `pos` should face: toward the capture point
## marker (Objectives/CapturePoint) if the level has one, otherwise toward the world origin.
## Used for the first spawn and every respawn, so nobody starts out staring at a wall.
func spawn_yaw(pos: Vector3) -> float:
	var target := Vector3.ZERO
	var marker := get_node_or_null("Objectives/CapturePoint")
	if marker is Node3D: target = marker.global_position
	var dir := target - pos
	if Vector2(dir.x, dir.z).length() < 0.1: return 0.0
	# Godot's "forward" is -Z, so the yaw that looks along `dir` is atan2(-x, -z).
	return atan2(-dir.x, -dir.z)


## Where a player comes back after dying (called on the player's own peer).
## Free-for-all picks a fresh safe spot each time; team modes reuse the player's team spawn.
func get_respawn_position(player: Node) -> Vector3:
	if MODES[mode].teams == "everyone":
		return _random_ffa_spawn()
	return player.spawn_position


## Spawn points placed in the level (Marker3D children of SpawnPoints/<group>).
## Returns their world positions, or an empty array if the group doesn't exist.
func get_spawn_points(group: String) -> Array:
	var holder := get_node_or_null("SpawnPoints/" + group)
	if holder == null: return []
	return holder.get_children().filter(func(m): return m is Node3D).map(func(m): return m.global_position)


# A free-for-all spawn: one of the 3 spawn points furthest from everyone alive (a bit random
# so people don't always appear in the same spot).
func _random_ffa_spawn() -> Vector3:
	var points := get_spawn_points("FFA")
	if points.is_empty():
		# No markers in the level: make up 8 random points inside DM_SPAWN_AREA, 1 m above the ground.
		for i in 8: points.append(Vector3(randf_range(DM_SPAWN_AREA.position.x, DM_SPAWN_AREA.end.x), 1.0, randf_range(DM_SPAWN_AREA.position.y, DM_SPAWN_AREA.end.y)))
	# Score each point by the distance to the closest living player (bigger = safer).
	var scored := []
	for p in points:
		var nearest := INF
		for other in _players():
			if !other.is_dead: nearest = minf(nearest, p.distance_to(other.global_position))
		scored.append([nearest, p])
	# Safest first, then pick randomly among the top 3.
	scored.sort_custom(func(a, b): return a[0] > b[0])
	return scored[randi() % mini(3, scored.size())][1]


# A random spawn point of this team (or the fallback position with a little sideways spread).
func _team_spawn(team: int) -> Vector3:
	var points := get_spawn_points(TEAM_SPAWN_GROUPS[clampi(team, 0, 1)])
	if points.is_empty(): return TEAM_SPAWNS[clampi(team, 0, 1)] + Vector3(0, 0, randf_range(-4.0, 4.0))
	return points.pick_random()


# --- Navigation for bots -------------------------------------------------------------------

## Bakes a navigation mesh from the level's static collision, so bots can find their way
## through doors and up stairs. Runs once on the server when the game starts (about a second
## for a map this size). Re-done automatically whenever the map changes, nothing to maintain.
## A navigation mesh is a simplified "walkable floor" made of polygons; bots ask the
## NavigationServer for a path across it (see bot_brain.gd). Clients don't need it.
func _setup_navigation() -> void:
	if has_node("Navigation"): return
	if get_node_or_null("FuncGodotMap") == null: return
	var nm := NavigationMesh.new()
	# The size of the "agent" (a bot) - the mesh keeps this far from walls and skips gaps it can't fit through.
	nm.agent_radius = 0.75          # metres; how close to a wall a bot's centre may get (some margin so they don't scrape corners; a multiple of cell_size)
	nm.agent_height = 2.0           # metres; places with a lower ceiling are not walkable
	nm.agent_max_climb = 0.5        # the stair steps are 0.5 m (keep these multiples of cell_height)
	nm.agent_max_slope = 46.0       # degrees; steeper ramps count as walls
	# The baker works on a grid of little boxes ("voxels"): smaller = more exact but slower to bake.
	nm.cell_size = 0.25
	nm.cell_height = 0.25
	# Build it from the static collision shapes (not the visible meshes), only physics layer 1
	# (the world), and look through every child of the map node, not just the node itself.
	nm.geometry_parsed_geometry_type = NavigationMesh.PARSED_GEOMETRY_STATIC_COLLIDERS
	# Layer 1 = the world. In Wave Survival also layer 6 (player-only blockers at the mouths of
	# the dead-end corridors), so bots don't plan routes into places they can't enter.
	nm.geometry_collision_mask = 0b01 | (PLAYER_BLOCKER_LAYER if mode == "wave_survival" else 0)
	nm.geometry_source_geometry_mode = NavigationMesh.SOURCE_GEOMETRY_ROOT_NODE_CHILDREN
	# Team doors start closed, so the baker would see a wall in every spawn doorway and bots
	# could never find a path out of spawn. Take them off the world layer while parsing, so the
	# doorways count as open floor (the door opens by itself when a teammate walks up to it).
	var doors := find_children("*", "AnimatableBody3D", true, false).filter(func(n): return n.has_method("is_team_door") or n.is_in_group("nav_ignore"))
	var door_layers := doors.map(func(d): return d.collision_layer)
	for d in doors: d.collision_layer = 0
	# Two steps: collect the geometry from the scene, then bake the mesh from it.
	# The whole level is parsed (not just FuncGodotMap), so props placed in the scene (crates,
	# blockout boxes) are walked around too. Players are CharacterBody3D, so they're never included.
	var source := NavigationMeshSourceGeometryData3D.new()
	NavigationServer3D.parse_source_geometry_data(nm, source, self)
	for i in doors.size(): doors[i].collision_layer = door_layers[i]
	NavigationServer3D.bake_from_source_geometry_data(nm, source)
	fix_nav_t_junctions(nm)
	# A NavigationRegion3D puts the baked mesh into the world so pathfinding can use it.
	var region := NavigationRegion3D.new()
	region.name = "Navigation"
	region.navigation_mesh = nm
	add_child(region)
	if mode == "wave_survival":
		_setup_zombie_navigation(source)


## Wave Survival: a second navigation mesh just for the zombies, on its own navigation map.
## The bots' mesh keeps 0.75 m from every wall, so a passage narrower than 1.5 m (like the
## crawl space under the stairs) has no walkable floor in it at all - the zombies' path then
## ends at the closest point OUTSIDE it and they just push against the wall. Zombies are
## thinner than that (0.44-0.51 m), so this mesh uses 0.5 m. A separate map keeps the bots'
## pathfinding exactly as it was. zombie.gd and wave_survival.gd read it from the
## "zombie_nav_map" meta.
func _setup_zombie_navigation(source: NavigationMeshSourceGeometryData3D) -> void:
	var nm := NavigationMesh.new()
	nm.agent_radius = 0.5
	nm.agent_height = 2.0
	nm.agent_max_climb = 0.5
	nm.agent_max_slope = 46.0
	nm.cell_size = 0.25
	nm.cell_height = 0.25
	# Zombies walk straight through the player blockers (they spawn behind them), so their mesh
	# is parsed again with the world layer only.
	nm.geometry_parsed_geometry_type = NavigationMesh.PARSED_GEOMETRY_STATIC_COLLIDERS
	nm.geometry_collision_mask = 0b01
	nm.geometry_source_geometry_mode = NavigationMesh.SOURCE_GEOMETRY_ROOT_NODE_CHILDREN
	var doors := find_children("*", "AnimatableBody3D", true, false).filter(func(n): return n.has_method("is_team_door") or n.is_in_group("nav_ignore"))
	var door_layers := doors.map(func(d): return d.collision_layer)
	for d in doors: d.collision_layer = 0
	source = NavigationMeshSourceGeometryData3D.new()
	NavigationServer3D.parse_source_geometry_data(nm, source, self)
	for i in doors.size(): doors[i].collision_layer = door_layers[i]
	NavigationServer3D.bake_from_source_geometry_data(nm, source)
	fix_nav_t_junctions(nm)
	var zmap := NavigationServer3D.map_create()
	NavigationServer3D.map_set_cell_size(zmap, nm.cell_size)
	NavigationServer3D.map_set_cell_height(zmap, nm.cell_height)
	NavigationServer3D.map_set_up(zmap, Vector3.UP)
	NavigationServer3D.map_set_active(zmap, true)
	var region := NavigationRegion3D.new()
	region.name = "ZombieNavigation"
	region.navigation_mesh = nm
	add_child(region)
	region.set_navigation_map(zmap)
	set_meta("zombie_nav_map", zmap)
	var links := _add_zombie_nav_links(nm, zmap, doors.map(func(d): return d.get_rid()))
	# The map and links aren't nodes, so free them ourselves when the level goes away.
	region.tree_exiting.connect(func():
		for l in links: NavigationServer3D.free_rid(l)
		NavigationServer3D.free_rid(zmap))


## The baker sometimes leaves a "T-junction": one polygon's edge runs straight past a corner of
## the polygons next to it, without that corner being on the edge itself. The NavigationServer
## only joins polygons that share a whole edge (same two corners), so the floor on the two sides
## counts as NOT connected - in Wave Survival the zombies could not walk from the upper corridor
## into the ramp that leads to the top floors and the arena. This puts the missing corner into
## such edges. The extra corner lies exactly on the straight edge, so the polygon stays convex.
## Returns how many corners were added.
static func fix_nav_t_junctions(nm: NavigationMesh) -> int:
	var verts := nm.get_vertices()
	var polys: Array = []
	for i in nm.get_polygon_count(): polys.append(nm.get_polygon(i))
	# Edges used by only one polygon are open edges - the only ones that can have this problem.
	var uses := {}
	for p: PackedInt32Array in polys:
		for a in p.size():
			var key := Vector2i(mini(p[a], p[(a + 1) % p.size()]), maxi(p[a], p[(a + 1) % p.size()]))
			uses[key] = int(uses.get(key, 0)) + 1
	var grid := {}   # 1 m cells (x, z) -> vertex indices, so each edge only looks at nearby corners
	for i in verts.size():
		var c := Vector2i(floori(verts[i].x), floori(verts[i].z))
		if !grid.has(c): grid[c] = []
		grid[c].append(i)
	var added := 0
	var out: Array = []
	for p: PackedInt32Array in polys:
		var q := PackedInt32Array()
		for a in p.size():
			var i: int = p[a]
			var j: int = p[(a + 1) % p.size()]
			q.append(i)
			if int(uses[Vector2i(mini(i, j), maxi(i, j))]) != 1: continue
			var va: Vector3 = verts[i]
			var ab: Vector3 = verts[j] - va
			var len2 := ab.length_squared()
			if len2 < 0.0001: continue
			var found: Array = []   # [t along the edge, vertex]
			for gx in range(floori(minf(va.x, verts[j].x)), floori(maxf(va.x, verts[j].x)) + 1):
				for gz in range(floori(minf(va.z, verts[j].z)), floori(maxf(va.z, verts[j].z)) + 1):
					for k: int in grid.get(Vector2i(gx, gz), []):
						if k == i or k == j: continue
						var t := (verts[k] - va).dot(ab) / len2
						if t <= 0.001 or t >= 0.999: continue
						if (va + ab * t).distance_to(verts[k]) < 0.05: found.append([t, k])
			found.sort_custom(func(x, y): return x[0] < y[0])
			for f in found:
				q.append(f[1])
				added += 1
		out.append(q)
	if added > 0:
		nm.clear_polygons()
		for q in out: nm.add_polygon(q)
	return added


## Wave Survival: places the players reach by dropping off a ledge, hopping up a low ledge or
## stepping over a small gap have no floor connection in the zombies' mesh, so a zombie could
## never follow a player there. This finds such spots - an open edge of one piece of floor
## close to an open edge of another piece that isn't connected to it - and adds navigation
## links there, which paths can use like a bit of floor. Every link is checked with rays first
## (no links through walls or ceilings; the doors are ignored, zombies walk through them).
## Small gaps and low ledges get two-way links, deeper drops one-way (down only).
## Returns the link RIDs (the caller frees them).
const LINK_MAX_GAP := 2.5      ## metres sideways between the two edges
const LINK_MAX_HOP := 2.2      ## metres up a zombie can hop (zombie.gd jumps at such links)
const LINK_MAX_DROP := 9.0     ## metres down
const LINK_MIN_PIECE := 12     ## ignore floor pieces smaller than this many polygons (roof bits)
const LINK_SPACING := 10.0     ## metres between links joining the same two pieces
const LINK_PER_PAIR := 3
func _add_zombie_nav_links(nm: NavigationMesh, zmap: RID, ignore: Array) -> Array:
	var t0 := Time.get_ticks_msec()
	var verts := nm.get_vertices()
	var polys: Array = []
	for i in nm.get_polygon_count(): polys.append(nm.get_polygon(i))
	# 1. Pieces of floor (polygons joined by shared edges).
	var parent := range(polys.size())
	var find := func(x: int) -> int:
		while parent[x] != x:
			parent[x] = parent[parent[x]]
			x = parent[x]
		return x
	var edge_owner := {}
	var open_edges := {}
	for pi in polys.size():
		var p: PackedInt32Array = polys[pi]
		for a in p.size():
			var key := Vector2i(mini(p[a], p[(a + 1) % p.size()]), maxi(p[a], p[(a + 1) % p.size()]))
			if edge_owner.has(key):
				var ra: int = find.call(pi)
				var rb: int = find.call(edge_owner[key])
				if ra != rb: parent[ra] = rb
				open_edges.erase(key)
			else:
				edge_owner[key] = pi
				open_edges[key] = pi
	var piece_size := {}
	var piece_y := {}
	for pi in polys.size():
		var r: int = find.call(pi)
		piece_size[r] = int(piece_size.get(r, 0)) + 1
		piece_y[r] = float(piece_y.get(r, 0.0)) + verts[polys[pi][0]].y
	# 2. Points every 0.6 m along the open edges (+ which way is "off the edge"), in 2.5 m cells.
	var pts := PackedVector3Array()
	var out_dir := PackedVector3Array()
	var piece_of := PackedInt32Array()
	var cells := {}
	for key: Vector2i in open_edges:
		var pi: int = open_edges[key]
		var r: int = find.call(pi)
		if int(piece_size[r]) < LINK_MIN_PIECE or float(piece_y[r]) / int(piece_size[r]) < -10.0: continue
		var a: Vector3 = verts[key.x]
		var b: Vector3 = verts[key.y]
		var centre := Vector3.ZERO
		for vi in polys[pi]: centre += verts[vi]
		centre /= polys[pi].size()
		var nrm := Vector3(-(b.z - a.z), 0.0, b.x - a.x).normalized()
		if nrm.dot((a + b) * 0.5 - centre) < 0.0: nrm = -nrm
		var n := maxi(1, ceili(a.distance_to(b) / 0.6))
		for s in n + 1:
			var p := a.lerp(b, float(s) / n)
			var c := Vector2i(floori(p.x / LINK_MAX_GAP), floori(p.z / LINK_MAX_GAP))
			if !cells.has(c): cells[c] = []
			cells[c].append(pts.size())
			pts.append(p)
			out_dir.append(nrm)
			piece_of.append(r)
	# 3. Close pairs of points on different pieces, cheapest first per pair of pieces.
	var cands := {}   # [piece, piece, two-way] -> [[cost, i, j]]
	for i in pts.size():
		var pa := pts[i]
		var c := Vector2i(floori(pa.x / LINK_MAX_GAP), floori(pa.z / LINK_MAX_GAP))
		for dx in [-1, 0, 1]:
			for dz in [-1, 0, 1]:
				for j: int in cells.get(c + Vector2i(dx, dz), []):
					if piece_of[j] == piece_of[i]: continue
					var pb := pts[j]
					var h := Vector2(pb.x - pa.x, pb.z - pa.z).length()
					var dy := pb.y - pa.y
					if h > LINK_MAX_GAP or dy > LINK_MAX_HOP or dy < -LINK_MAX_DROP: continue
					var two_way := dy >= -LINK_MAX_HOP
					if two_way and piece_of[i] > piece_of[j]: continue   # the pair is found from both sides
					var key := Vector3i(piece_of[i], piece_of[j], 1 if two_way else 0)
					if !cands.has(key): cands[key] = []
					cands[key].append([h + absf(dy) * 0.3, i, j])
	# 4. Per pair the cheapest few that rays say are clear, spread out.
	var space := get_world_3d().direct_space_state
	var links := []
	var tops := PackedVector3Array()   # upper ends of the links up a ledge (zombie.gd hops there)
	for key: Vector3i in cands:
		var list: Array = cands[key]
		list.sort_custom(func(x, y): return x[0] < y[0])
		var used: Array = []
		var tries := 0
		for cand in list:
			if used.size() >= LINK_PER_PAIR or tries > 60: break
			var i: int = cand[1]
			var j: int = cand[2]
			if used.any(func(u): return u.distance_to(pts[i]) < LINK_SPACING): continue
			tries += 1
			var ends := _link_ends(space, pts[i], out_dir[i], pts[j], out_dir[j], ignore)
			if ends.is_empty(): continue
			used.append(pts[i])
			var l := NavigationServer3D.link_create()
			NavigationServer3D.link_set_map(l, zmap)
			NavigationServer3D.link_set_start_position(l, ends[0])
			NavigationServer3D.link_set_end_position(l, ends[1])
			NavigationServer3D.link_set_bidirectional(l, key.z == 1)
			NavigationServer3D.link_set_enabled(l, true)
			links.append(l)
			if absf(ends[0].y - ends[1].y) > 0.6: tops.append(ends[0] if ends[0].y > ends[1].y else ends[1])
	set_meta("zombie_link_tops", tops)
	print("[nav] zombie mesh: %d links added (%d ms)" % [links.size(), Time.get_ticks_msec() - t0])
	return links


## Where a link between edge points a and b really goes, checked with rays - [start, end], or []
## if something is in the way. Same height (a small gap): straight across. Different heights:
## from the upper edge out past the lip (the mesh stops 0.5 m before every edge), then straight
## down to the floor below, which must be next to the lower edge point. Links start at a.
func _link_ends(space: PhysicsDirectSpaceState3D, a: Vector3, a_out: Vector3, b: Vector3, b_out: Vector3, ignore: Array) -> Array:
	if absf(a.y - b.y) <= 0.6:
		return [a, b] if _ray_clear(space, a + Vector3.UP * 0.5, b + Vector3.UP * 0.5, ignore) else []
	var a_high := a.y > b.y
	var top := a if a_high else b
	var low := b if a_high else a
	var lip := top + (a_out if a_high else b_out) * 0.9
	if !_ray_clear(space, top + Vector3.UP * 0.5, lip + Vector3.UP * 0.5, ignore): return []
	var q := PhysicsRayQueryParameters3D.create(lip + Vector3.UP * 0.5, Vector3(lip.x, low.y - 1.0, lip.z), 0b01, ignore)
	var hit := space.intersect_ray(q)
	if hit.is_empty(): return []
	var land: Vector3 = hit.position
	if absf(land.y - low.y) > 0.6 or Vector2(land.x - low.x, land.z - low.z).length() > 1.6: return []
	return [top, land] if a_high else [land, top]


func _ray_clear(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, ignore: Array) -> bool:
	var q := PhysicsRayQueryParameters3D.create(from, to, 0b01, ignore)
	q.hit_from_inside = true
	return space.intersect_ray(q).is_empty()


# Server (connected to peer_disconnected) and for removing bots: frees the player's node.
# Because the node was made by the spawner, freeing it on the server removes it on every client too.
func remove_player(peer_id):
	if game_mode and multiplayer.is_server():
		game_mode.unregister_player(peer_id)
	_join_order.erase(peer_id)
	_peer_addrs.erase(peer_id)
	var player = get_node_or_null(str(peer_id))
	if player:
		player.queue_free()


# Client: the spawner's "spawned" signal (connected in the .tscn) fires on clients whenever the
# server's spawner created a node here. If it is OUR player (we are its authority), hook up the HUD.
func _on_multiplayer_spawner_spawned(node):
	if node.is_multiplayer_authority():
		_setup_local_hud(node)


# Everyone except dedicated servers: connects the HUD, pause menu and game mode to the local player.
func _setup_local_hud(player) -> void:
	hud.bind_player(player)
	if !_pending_state.is_empty():
		# Back after a host migration: carry on exactly where we were.
		_apply_player_state(player, _pending_state)
		_pending_state = {}
	var side := "Team %s" % TEAM_NAMES[player.team] if MODES[mode].teams == "chosen" else ("Co-op" if MODES[mode].teams == "coop" else "Free for all")
	_local_class = player.get_meta("class_index", _local_class)
	hud.set_class_text("%s  |  %s  |  %s" % [MODES[mode].name, CLASS_NAMES[_local_class], side])
	pause_menu.set_current_class(_local_class)
	var where := "Hosting on port %d" % _server_port if multiplayer.is_server() else "Connected to %s:%d" % [_address, _join_port]
	pause_menu.bind(player, multiplayer.is_server(), "%s  |  %s" % [MODES[mode].name, where])
	_update_pause_bot_info()
	if game_mode:
		game_mode.bind_local_player(player)


# --- Switching class (Esc menu > Change class, or the , key) -------------------------------

## Asks the server to swap our player for one of another class. Your score is kept.
## If you're alive, it counts as a death and you come back after the normal respawn wait
## (so switching can't be used to escape a fight at full health); if you're already dead,
## you come back as the new class when your respawn timer runs out.
## Runs on the local player's peer (client or host).
func request_class_change(class_index: int) -> void:
	var me = get_node_or_null(str(multiplayer.get_unique_id()))
	if me == null or me.get_meta("class_index", -1) == class_index: return
	# How long the new body should stay dead: what's left of the current timer (at least 0.3 s),
	# or a full respawn wait if we're alive.
	var dead_for: float = maxf(me._respawn_left, 0.3) if me.is_dead else me.respawn_delay
	# Stop sending this body's position etc.: the server is about to replace it, and updates that
	# arrive after it's gone only cause "Ignoring sync data ... for missing node" errors everywhere.
	# (Turned back on after a second in case the server said no and the body is still here.)
	var sync := me.get_node_or_null("MultiplayerSynchronizer") as MultiplayerSynchronizer
	if sync and !multiplayer.is_server():
		sync.public_visibility = false
		get_tree().create_timer(1.0).timeout.connect(_resume_sync.bind(sync))
	_change_class.rpc_id(1, class_index, dead_for)


func _resume_sync(sync) -> void:   # untyped: the body (and its synchronizer) may be freed by now
	if is_instance_valid(sync) and sync.is_inside_tree(): sync.public_visibility = true


# Server only. "call_local" lets the host call this on itself with the same rpc_id(1, ...) line
# a client uses (without it, Godot refuses to run an RPC aimed at your own peer id).
@rpc("any_peer", "call_local", "reliable")
func _change_class(class_index: int, dead_for: float) -> void:
	if !multiplayer.is_server(): return
	# Who asked. Safety net: if there's no remote sender (0), the call came from this machine, so it's us.
	var id := multiplayer.get_remote_sender_id()
	if id == 0: id = multiplayer.get_unique_id()
	var old = get_node_or_null(str(id))
	# Ignore bad requests (class 0, the plain "Player", can't be picked here) and no-op switches.
	if old == null or class_index < 1 or class_index >= CLASS_SCENES.size(): return
	if old.get_meta("class_index", -1) == class_index: return
	if !old.is_dead and game_mode:
		game_mode.process_death(id, 0)   # switching mid-fight counts as a death (nobody gets points)
	var team: int = old.team
	var nm: String = old.player_name
	# Take the old body out first, so its despawn reaches clients before the new spawn
	# (both use the same node name).
	# queue_free alone would only delete it at the end of the frame, so the new player (also
	# called "<id>") would get renamed by Godot to avoid the clash and stop matching on clients.
	remove_child(old)
	old.queue_free()
	# clampf: the dead time came from a client, so keep it sensible (0.3 - 10 s).
	add_player(id, class_index, team, nm, false, clampf(dead_for, 0.3, 10.0))


# --- Ammo drops: everyone who dies leaves an ammo box ----------------------------------------

## Called on the peer of a player who just died.
## (The dying player's own peer notices the death, but only the server may create drops.)
func request_ammo_drop(pos: Vector3) -> void:
	if multiplayer.multiplayer_peer == null: return
	if multiplayer.is_server(): _drop_ammo(pos)
	else: _request_drop.rpc_id(1, pos)


# Client -> server: "I died here, please drop a box".
@rpc("any_peer", "reliable")
func _request_drop(pos: Vector3) -> void:
	if multiplayer.is_server(): _drop_ammo(pos)


# Server only: finds the ground and tells everyone to create the box.
func _drop_ammo(pos: Vector3) -> void:
	# Put it on the ground under where they died (they might have died mid-air).
	# A ray from just above the body straight down up to 40 m, hitting only physics layer 1 (the world).
	var q := PhysicsRayQueryParameters3D.create(pos + Vector3.UP * 0.5, pos + Vector3.DOWN * 40.0, 0b01)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty(): return   # died over the void (fell off): nowhere to put it
	pos = hit.position
	_drop_seq += 1
	# .rpc() without an id = call on every peer; "call_local" below makes it run on the server too.
	_spawn_drop.rpc("Drop%d" % _drop_seq, pos)


# Server -> everyone: create the ammo box. Every peer makes its own copy with the same name,
# so picking it up (handled by the pickup script) refers to the same node everywhere.
@rpc("authority", "call_local", "reliable")
func _spawn_drop(drop_name: String, pos: Vector3) -> void:
	# Drops go under the game mode when there is one (bots look for pickups there), else the level.
	var parent: Node = game_mode if game_mode else self
	if parent.has_node(drop_name): return   # already have it (e.g. sent twice to a late joiner)
	var d = AMMO_DROP_SCENE.instantiate()
	d.name = drop_name
	d.single_use = true
	d.lifetime = DROP_LIFETIME
	d.amount = DROP_AMOUNT
	d.scale = Vector3.ONE * 0.9   # the small ammo box model, slightly smaller than on the map
	parent.add_child(d)
	d.global_position = pos
	if multiplayer.is_server():
		# Remember it for players who join later (see _on_peer_connected); forget it when it's gone.
		_drops[drop_name] = pos
		d.tree_exiting.connect(func(): _drops.erase(drop_name))


# Everything a bot may shoot at: the players, plus whatever the game mode adds (Wave Survival's
# zombies). Bots skip teammates themselves, so in co-op only the zombies are left.
func get_combat_targets() -> Array:
	var out := _players()
	if game_mode and game_mode.has_method("get_extra_targets"):
		out.append_array(game_mode.get_extra_targets())
	return out


# Everyone: all player bodies currently in the level (players are CharacterBody3D children).
# Ones that are about to be deleted are skipped so counts are right during the same frame.
func _players() -> Array:
	return get_children().filter(func(n): return n is CharacterBody3D and !n.is_queued_for_deletion())


# --- Bots (server only) ---------------------------------------------------------------------
# Bots are normal player scenes with is_bot = true and a BotBrain child that "presses the keys".
# They live on the server, which is their multiplayer authority, and their movement is synced
# to clients just like a human player's. They get NEGATIVE ids (-1, -2, ...) so they can never
# clash with a real peer id (those are always positive) and so code can spot them easily.

## All bot players in the level.
func get_bots() -> Array:
	return _players().filter(func(p): return p.is_bot)


## Adds one bot if there's room. Returns false if the server is full.
func add_bot() -> bool:
	if !multiplayer.is_server(): return false
	if _players().size() >= MODES[mode].max_players: return false
	_bot_seq += 1
	# Pick the first western name no current bot is using.
	var used := get_bots().map(func(b): return b.player_name)
	var bot_name := ""
	for n in BOT_NAMES:
		if not used.has("%s [BOT]" % n):
			bot_name = "%s [BOT]" % n
			break
	if bot_name == "": bot_name = "Bot %d [BOT]" % _bot_seq
	# team -1 = "Auto": add_player puts the bot on the smaller team.
	add_player(-_bot_seq, BOT_CLASSES.pick_random(), -1, bot_name, true)   # bots have negative ids
	return true


## Removes the newest bot (server only; does nothing if there are none).
func remove_bot() -> void:
	var bots := get_bots()
	if multiplayer.is_server() and !bots.is_empty():
		remove_player(bots[-1].combat_id)


## Changes how well all bots play (0 easy, 1 normal, 2 hard). Called from the Esc menu.
## A listen-server host's choice is also saved as their default for next time.
func set_bot_difficulty(level_index: int) -> void:
	bot_difficulty = clampi(level_index, 0, 2)
	if !is_dedicated_server: GameSettings.set_value("bot_difficulty", bot_difficulty)
	for b in get_bots():
		var brain = b.get_node_or_null("BotBrain")
		if brain: brain.difficulty = bot_difficulty
	_update_pause_bot_info()


# Server: gives a freshly spawned bot body its AI.
func _attach_bot_brain(player: Node) -> void:
	var brain = BotBrain.new()
	brain.name = "BotBrain"
	brain.player = player
	brain.level = self
	brain.difficulty = bot_difficulty
	player.add_child(brain)
	# A bot added while the end-of-match results are showing stands still like everyone else.
	player.frozen = game_mode != null and game_mode.phase == "results"
	# Bots die on the server, so they report straight to the game mode.
	# (Human players report their own death from their own peer through an RPC instead.)
	player.died.connect(_on_bot_died.bind(player.combat_id))


# The "died" signal gives the killer's id; bind() added the bot's own id as the second argument.
func _on_bot_died(killer_id: int, bot_id: int) -> void:
	var bot = get_node_or_null(str(bot_id))
	var assisters: Array = bot.get_assisters(killer_id) if bot else []
	if game_mode: game_mode.process_death(bot_id, killer_id, assisters)


# A person joined and the server is over its player limit: a bot makes room (like TF2's bot quota).
func _trim_bots() -> void:
	while _players().size() > MODES[mode].max_players and !get_bots().is_empty():
		remove_bot()


# Shows the current bot count and difficulty in the Esc menu.
func _update_pause_bot_info() -> void:
	pause_menu.set_bot_info(get_bots().size(), bot_difficulty)


# The team (0 Red / 1 Blue) with fewer players; Red on a tie. Used for "Auto" team.
func _smaller_team() -> int:
	var counts := [0, 0]
	for p in _players():
		if p.team >= 0 and p.team < counts.size(): counts[p.team] += 1
	return 0 if counts[0] <= counts[1] else 1


# --- Server listing: query answers, master heartbeats, idle shutdown -------------------------
# How players find servers:
#  - Every game server (dedicated or a player hosting) runs a ServerQuery node that answers small
#    UDP "who are you?" packets on game port + 100. LAN browsing and ping use this.
#  - Dedicated servers ALSO send a heartbeat (HTTP POST with _server_info()) to the master server
#    every HEARTBEAT_SECONDS, so they show up in the online list and Quick Play.
#  - Listen servers (a player hosting) only appear on the LAN; they don't contact the master.

# Server (listen or dedicated): starts the query responder and, for dedicated servers, heartbeats.
func _start_server_services(port: int) -> void:
	_server_port = port
	# A unique-enough id: current time + a random number. The same server reached two ways
	# (LAN and online) has the same id, so the browser shows it only once.
	_server_id = "%d-%d" % [Time.get_unix_time_from_system(), randi() % 100000]
	var query = ServerQuery.new()
	query.name = "ServerQuery"
	query.info_provider = _server_info   # the query node calls this to get fresh info for each answer
	add_child(query)
	query.start(port)
	if is_dedicated_server and _master_url != "":
		_heartbeat_http = HTTPRequest.new()
		_heartbeat_http.timeout = 4.0   # seconds; give up on a slow master before the next beat
		add_child(_heartbeat_http)
		_heartbeat_left = 0.0   # first heartbeat right away


# The info this server advertises (to UDP queries and in heartbeats). "v" is the protocol version:
# browsers and the master ignore servers with a different one.
func _server_info() -> Dictionary:
	return {
		v = NetConfig.PROTOCOL_VERSION, id = _server_id, name = server_name, mode = mode, sub_mode = sub_mode,
		map = map_name, players = _players().size(), max_players = MODES[mode].max_players,
		port = _server_port, dedicated = is_dedicated_server,
	}


# Dedicated server only: sends heartbeats and shuts down after being empty for too long.
func _process(delta: float) -> void:
	# Any server (listen or dedicated) keeps every client ready to take over or rejoin.
	if multiplayer.multiplayer_peer != null and multiplayer.is_server() and !multiplayer.get_peers().is_empty():
		_migration_left -= delta
		if _migration_left <= 0.0:
			_migration_left = MIGRATION_INFO_SECONDS
			_migration_info.rpc(_migration_candidates(), _snapshot())
	# Client: keep a fresh copy of our own player's state, in case the host goes away.
	if multiplayer.multiplayer_peer != null and !multiplayer.is_server() and _my_id != 0:
		_my_state_left -= delta
		if _my_state_left <= 0.0:
			_my_state_left = 0.1
			var me = get_node_or_null(str(_my_id))
			if me and !me.is_queued_for_deletion():
				_my_last_state = _player_state(me)
				_my_last_state["class"] = int(me.get_meta("class_index", _local_class))
				_my_last_state["team"] = me.team
	if !is_dedicated_server: return
	if _heartbeat_http:
		_heartbeat_left -= delta
		if _heartbeat_left <= 0.0:
			_heartbeat_left = HEARTBEAT_SECONDS
			# An HTTPRequest node can only do one request at a time, so drop a stuck old one first.
			_heartbeat_http.cancel_request()
			# POST <master>/heartbeat with our info as JSON. We don't wait for or read the answer.
			_heartbeat_http.request(_master_url + "/heartbeat", ["Content-Type: application/json"],
				HTTPClient.METHOD_POST, JSON.stringify(_server_info()))
	if _quit_when_empty > 0.0:
		# Bots count as players here, so a server with bots never counts as empty.
		_empty_for = _empty_for + delta if _players().is_empty() else 0.0
		if _empty_for >= _quit_when_empty:
			print("[server] Nobody played for %d s - shutting down." % int(_quit_when_empty))
			get_tree().quit()


# The computer's login name ("USERNAME" on Windows, "USER" on Linux/macOS).
# Not used at the moment - GameSettings.get_value("player_name") does the same thing.
func _user_name() -> String:
	var n := OS.get_environment("USERNAME")
	if n == "": n = OS.get_environment("USER")
	return n if n != "" else "Player"


# --- Leaving / errors ---------------------------------------------------------------------

## Leave on purpose (pause menu). If we're hosting, everyone else gets sent back to their menu.
## (Closing the host's connection makes every client's server_disconnected signal fire.)
func leave_match() -> void:
	_leaving = true
	enet_peer.close()
	_back_to_menu("")


# Client: the server shut down or the host left.
func _on_server_disconnected() -> void:
	# The host left or crashed: if we know who takes over, keep the match going.
	if !_leaving and !_mig_candidates.is_empty() and !_mig_snapshot.is_empty():
		_start_migration.call_deferred()   # not in the middle of the network callback
		return
	_back_to_menu("Lost connection: the server closed or the host left.")

# Client: joining failed (wrong address, server full or not running, firewall...).
func _on_connection_failed() -> void:
	if _migrating:
		_migration_step()   # that address didn't work: try the next one / the next player
		return
	_back_to_menu("Could not connect to %s." % _address)


# Ends networking and returns to the main menu, showing `message` there (empty = no message).
func _back_to_menu(message: String) -> void:
	multiplayer.multiplayer_peer = null   # stop all networking for this game instance
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	# Give up the shared "Level" name right away, so a level started next gets it.
	name = "OldLevel"
	# Deferred: if hosting fails inside _ready, the menu hasn't made this level the "current
	# scene" yet - changing scenes right now would delete the MENU and leave this level running
	# invisibly underneath the next one (two maps on top of each other, doors that don't work).
	# Waiting until the end of the frame means the scene change deletes this level as it should.
	if ResourceLoader.exists(MAIN_MENU_SCENE):
		# `notice` is a static variable on the menu script, so it survives the scene change;
		# the menu shows it when it opens.
		load("res://Scenes/UI/main_menu.gd").notice = message
		get_tree().change_scene_to_file.call_deferred(MAIN_MENU_SCENE)
	else:
		push_warning(message)
		get_tree().reload_current_scene.call_deferred()


# --- Host migration ----------------------------------------------------------------------------
# If the host leaves (or their game crashes), the match carries on with another player as host.
#
#  1. While the match runs, the server sends every client, twice a second (_migration_info):
#      - the TAKEOVER ORDER: human players in the order they joined, each with the addresses
#        others could reach them on (their LAN addresses first, then the address the host saw,
#        which is their internet address for players outside the host's network);
#      - a SNAPSHOT of the match: mode, scoreboard, the game mode's timers/state, the bots.
#  2. When the server goes away, every client swaps to a fresh copy of the level and walks the
#     takeover order (_migration_step): if the next player in the list is US, we host the game
#     (host_game restores the snapshot); otherwise we try to connect to that player's addresses,
#     and if none of them answers in time, move on to the next player. So if the first player
#     can't be reached (closed port), the second one takes over, and so on.
#  3. Returning players tell the new host who they were before (request_spawn's old_id), so
#     they get their scoreboard line back (take_migrated_stats). Bots keep their ids.
#  4. Nobody respawns: every player remembers their own body (position, view, health, ammo,
#     weapon, dead + respawn timer, boost) and puts it back as soon as their new body appears
#     (_pending_state / _apply_player_state). The snapshot does the same for the bots, and also
#     keeps which pickups are taken (and their timers) and dropped ammo boxes.
# Scores, timers, the capture point, waves, zombies and money carry on too. If nobody can take
# over, everyone goes back to the menu like before.
# Over the internet, the new host needs an open port just like the first host (UPnP is tried
# automatically if the first host used it).

## Server: the takeover order - human clients in the order they joined, with their addresses.
func _migration_candidates() -> Array:
	var out := []
	var peers := multiplayer.get_peers()
	for id in _join_order:
		if !peers.has(id): continue
		var p = get_node_or_null(str(id))
		out.append({"id": id, "name": p.player_name if p else "Player", "addrs": _addresses_of(id)})
	return out


## Server: where other players could reach client `id` - the LAN addresses it reported, then
## the address we see it connecting from (its internet address if it's outside our network).
func _addresses_of(id: int) -> Array:
	var out := []
	for a in _peer_addrs.get(id, []):
		if !out.has(a): out.append(a)
	var pp := enet_peer.get_peer(id)
	if pp:
		var seen := pp.get_remote_address()
		# 127.x only works on the host's own PC, so it's useless to everyone else.
		if seen != "" and !seen.begins_with("127.") and !out.has(seen): out.append(seen)
	return out


## Server: everything a new host needs to carry on with this match.
func _snapshot() -> Dictionary:
	var bots := []
	for b in get_bots():
		bots.append({"id": b.combat_id, "class": int(b.get_meta("class_index", 1)), "team": b.team, "name": b.player_name, "state": _player_state(b)})
	# Map pickups (taken or not, and when they come back) and dropped ammo boxes.
	var pickups := []
	var drops := []
	if game_mode:
		for c in game_mode.get_children():
			if !c.has_method("set_available_local"): continue
			if c.single_use: drops.append([str(c.name), c.global_position, c.lifetime])
			else: pickups.append([str(c.name), c.available, c._respawn_left])
	var snap := {"mode": mode, "sub_mode": sub_mode, "port": _server_port, "bot_difficulty": bot_difficulty,
		"upnp": _used_upnp, "bots": bots, "bot_seq": _bot_seq, "stats": {}, "gm": {},
		"pickups": pickups, "drops": drops, "drop_seq": _drop_seq}
	if game_mode:
		var st = game_mode.get("stats")
		if st is Dictionary: snap.stats = st
		if game_mode.has_method("migration_state"): snap.gm = game_mode.migration_state()
	return snap


## Server -> clients, twice a second: who takes over, and the latest copy of the match.
## Reliable: with several players it's bigger than one network packet (~1.4 KB), and an
## unreliable message that big gets split up and is often lost.
@rpc("authority", "reliable")
func _migration_info(candidates: Array, snapshot: Dictionary) -> void:
	_mig_candidates = candidates
	_mig_snapshot = snapshot


## Client -> server: "these are my LAN addresses" (sent once after joining).
@rpc("any_peer", "reliable")
func _report_addresses(addrs: PackedStringArray) -> void:
	if !multiplayer.is_server(): return
	var clean := []
	for a in addrs.slice(0, 8):   # never trust a client: at most 8, and only real IP addresses
		if a.is_valid_ip_address(): clean.append(a)
	_peer_addrs[multiplayer.get_remote_sender_id()] = clean


## This computer's IPv4 addresses that other machines might reach: private LAN ones first
## (192.168.x, 10.x, 172.16-31.x), then any others. Loopback / self-assigned ones are skipped.
func _lan_addresses() -> PackedStringArray:
	var lan := PackedStringArray()
	var other := PackedStringArray()
	for a in IP.get_local_addresses():
		if !a.is_valid_ip_address() or a.contains(":"): continue   # IPv4 only
		if a.begins_with("127.") or a.begins_with("169.254."): continue
		var parts := a.split(".")
		var is_172 := parts[0] == "172" and parts[1].to_int() >= 16 and parts[1].to_int() <= 31
		if a.begins_with("192.168.") or a.begins_with("10.") or is_172: lan.append(a)
		else: other.append(a)
	lan.append_array(other)
	return lan


## Client: the host is gone. Swap to a fresh copy of this level that starts the takeover.
## (A fresh level means no leftover players, zombies or timers from the old server.)
func _start_migration() -> void:
	# Our body may already be gone (Godot removes everything the old server spawned when it
	# disconnects), so use the copy _process keeps of it.
	var my_state := _my_last_state
	if !my_state.is_empty():
		_local_class = int(my_state.get("class", _local_class))
		if MODES[mode].teams == "chosen": _local_team = int(my_state.get("team", _local_team))   # stay on the same team
	# The scoreboard (and team kills) also come to us reliably the moment they change, so our own
	# copy is newer than the last snapshot - a kill a split second before the host left still counts.
	if game_mode:
		var st = game_mode.get("stats")
		if st is Dictionary: _mig_snapshot["stats"] = st.duplicate(true)
		var tk = game_mode.get("team_kills")
		if tk is Array and _mig_snapshot.get("gm", {}).has("team_kills"): _mig_snapshot.gm.team_kills = tk.duplicate()
	var port := int(_mig_snapshot.get("port", _join_port))
	var cfg := {
		"host": false, "mode": mode, "class": _local_class, "team": _local_team, "name": _local_name,
		"address": _address, "port": port,
		"migration": {"candidates": _mig_candidates, "snapshot": _mig_snapshot, "my_old_id": _my_id, "index": 0, "addr_index": 0, "my_state": my_state},
	}
	# Stop listening first, so closing the old connection doesn't send us to the menu.
	if multiplayer.server_disconnected.is_connected(_on_server_disconnected):
		multiplayer.server_disconnected.disconnect(_on_server_disconnected)
	if multiplayer.connection_failed.is_connected(_on_connection_failed):
		multiplayer.connection_failed.disconnect(_on_connection_failed)
	enet_peer.close()
	multiplayer.multiplayer_peer = null
	_swap_level(scene_file_path, cfg)


## New level, started by _start_migration: show the message and begin the takeover.
func _begin_migration() -> void:
	_migrating = true
	mode = start_config.get("mode", mode)
	_local_class = int(start_config.get("class", 0))
	_local_team = int(start_config.get("team", 0))
	_pending_state = start_config.migration.get("my_state", {})
	_show_migration_text("The host left - finding a new host...")
	_migration_step()


## Walks the takeover order one step: host if it's our turn, otherwise try the next address of
## the current player, otherwise move on to the next player. Called again whenever an attempt fails.
func _migration_step() -> void:
	var m: Dictionary = start_config.migration
	var port := int(start_config.get("port", PORT))
	# Drop whatever attempt was running, and start the next one with a clean connection object.
	multiplayer.multiplayer_peer = null
	enet_peer.close()
	enet_peer = ENetMultiplayerPeer.new()
	_attempt += 1
	var candidates: Array = m.candidates
	while int(m.index) < candidates.size():
		var c: Dictionary = candidates[int(m.index)]
		if int(c.id) == int(m.my_old_id):
			# Everyone before us in the list couldn't be reached: we're the new host.
			_show_migration_text("The host left - you are the new host.")
			sub_mode = str(m.snapshot.get("sub_mode", sub_mode))
			if host_game(mode, _local_class, _local_team, bool(m.snapshot.get("upnp", false)), port):
				_migrating = false
				_hide_migration_text_later()
				return
			m.index = int(m.index) + 1   # couldn't open the port: the next player will try
			m.addr_index = 0
			continue
		var addrs: Array = Array(c.get("addrs", []))
		if int(m.addr_index) < addrs.size():
			var addr: String = str(addrs[int(m.addr_index)])
			m.addr_index = int(m.addr_index) + 1
			_show_migration_text("The host left - joining %s's game..." % c.get("name", "another player"))
			var my_attempt := _attempt
			# The very first try waits a moment, so the new host has time to start its server.
			if int(m.index) == 0 and int(m.addr_index) == 1:
				await get_tree().create_timer(1.0).timeout
				if my_attempt != _attempt or !is_inside_tree(): return
			join_game(addr, _local_class, _local_team, port)
			if my_attempt != _attempt: return   # join_game already failed and moved on
			# No answer in time: give up on this address. (_on_connected_to_server bumps _attempt,
			# so this does nothing once we're connected.)
			get_tree().create_timer(MIGRATION_ATTEMPT_SECONDS).timeout.connect(_on_attempt_timeout.bind(my_attempt))
			return
		m.index = int(m.index) + 1
		m.addr_index = 0
	_migrating = false
	_back_to_menu("The host left and no other player could take over the game.")


func _on_attempt_timeout(attempt: int) -> void:
	if attempt == _attempt and is_inside_tree(): _migration_step()


## New host: put the match back from the snapshot (before any player spawns).
func _restore_snapshot(snap: Dictionary) -> void:
	bot_difficulty = int(snap.get("bot_difficulty", 1))
	_bot_seq = int(snap.get("bot_seq", 0))
	_migrated_stats = Dictionary(snap.get("stats", {})).duplicate(true)
	if game_mode and game_mode.has_method("restore_migration"):
		game_mode.restore_migration(snap.get("gm", {}))
	if game_mode:
		for entry in snap.get("pickups", []):
			var pk = game_mode.get_node_or_null(str(entry[0]))
			if pk and pk.has_method("set_available_local"):
				pk.set_available_local(bool(entry[1]))
				pk._respawn_left = float(entry[2])
	_drop_seq = int(snap.get("drop_seq", 0))
	for entry in snap.get("drops", []):
		_spawn_drop(str(entry[0]), entry[1])   # local only: clients get them when they connect
		var d = (game_mode if game_mode else self).get_node_or_null(str(entry[0]))
		if d: d.lifetime = float(entry[2])


## New host: bring the bots back with the same ids, names, classes and teams.
func _restore_bots(snap: Dictionary) -> void:
	for b in snap.get("bots", []):
		var id := int(b.id)
		_old_ids[id] = id   # same id, so their scoreboard line matches straight away
		add_player(id, int(b["class"]), int(b.team), str(b.name), true)
		_bot_seq = maxi(_bot_seq, -id)
		var body = get_node_or_null(str(id))
		if body: _apply_player_state(body, b.get("state", {}))


## Game modes call this from register_player: the scoreboard line this player had before the
## host left, or null for a new player. Each line is handed out once.
func take_migrated_stats(new_id: int):
	if !_old_ids.has(new_id): return null
	var old = _old_ids[new_id]
	if !_migrated_stats.has(old): return null
	var entry = _migrated_stats[old]
	_migrated_stats.erase(old)
	return entry


## Everything about a player's body that should survive a host migration.
func _player_state(p) -> Dictionary:
	var d := {"pos": p.global_position, "yaw": p.rotation.y, "pitch": p.camera.rotation.x,
		"vel": p.velocity, "health": p.health, "dead": p.is_dead, "respawn_left": p._respawn_left,
		"boost": p.get_boost_time_left(), "weapon": -1, "ammo": [],
		"smoke": [p._smoke_left, p._crash_damage_left, p._crash_slow_left]}
	var wm = p.weapon_manager
	if wm:
		d.weapon = wm.current_index
		for w in wm.weapons:
			if !w.uses_ammo():
				d.ammo.append([])
				continue
			# The syringe's "reserve" is read-only (it's worked out from its spare darts).
			var spare = w.get("_spare_darts")
			d.ammo.append([w.ammo, w.reserve if spare == null else spare])
	return d


## Puts a saved state back on a freshly spawned body (runs on the body's owner).
func _apply_player_state(p, d: Dictionary) -> void:
	if d.is_empty() or !is_instance_valid(p): return
	p.global_position = d.pos
	p.rotation.y = float(d.yaw)
	p.camera.rotation.x = float(d.pitch)
	p.velocity = d.vel
	p.force_update_transform()
	if bool(d.dead):
		# Still dead: no death message or kill (that already happened), just wait out the timer.
		p.health = 0
		p.is_dead = true
		p._respawn_left = maxf(float(d.respawn_left), 0.5)
	else:
		p.health = int(d.health)
	if float(d.boost) > 0.0: p.receive_boost(float(d.boost))
	var smoke: Array = d.get("smoke", [])
	if smoke.size() == 3 and !bool(d.dead) and p.has_method("restore_smoke"):
		p.restore_smoke(float(smoke[0]), float(smoke[1]), float(smoke[2]))
	var wm = p.weapon_manager
	if wm:
		var ammo: Array = d.get("ammo", [])
		for i in mini(ammo.size(), wm.weapons.size()):
			var w = wm.weapons[i]
			if ammo[i].is_empty() or !w.uses_ammo(): continue
			w.ammo = int(ammo[i][0])
			if w.get("_spare_darts") != null: w._spare_darts = int(ammo[i][1])
			else: w.reserve = int(ammo[i][1])
		if int(d.weapon) >= 0 and int(d.weapon) != wm.current_index: wm.select_weapon(int(d.weapon))
		var cur = wm.get_current_weapon()
		if cur: wm.weapon_status_changed.emit(cur)   # refresh the ammo counter
	p.health_changed.emit(p.health)


func _show_migration_text(text: String) -> void:
	if is_dedicated_server: return
	if _mig_label == null:
		_mig_label = Label.new()
		_mig_label.add_theme_font_size_override("font_size", 30)
		_mig_label.add_theme_constant_override("outline_size", 8)
		_mig_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
		_mig_label.add_theme_color_override("font_color", Color(1, 0.85, 0.4))
		_mig_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_mig_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		$CanvasLayer.add_child(_mig_label)
		_mig_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
		_mig_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_mig_label.position.y += 140
	_mig_label.text = text
	_mig_label.show()


func _hide_migration_text_later() -> void:
	await get_tree().create_timer(4.0).timeout
	if is_instance_valid(_mig_label): _mig_label.hide()


## Closing the game window: say goodbye on the network first, so (if we're the host) the other
## players start the migration right away instead of waiting for a timeout.
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and multiplayer.multiplayer_peer != null:
		_leaving = true
		enet_peer.close()


# --- Helpers ---------------------------------------------------------------------------------

# Arguments after "--" on the command line, e.g. -- --server --mode=deathmatch --port=9999
# Turned into a Dictionary: {"server": "true", "mode": "deathmatch", "port": "9999"}
# (all values are strings; a flag without "=" gets "true").
func _parse_user_args() -> Dictionary:
	var out := {}
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		out[kv[0]] = kv[1] if kv.size() > 1 else "true"
	return out


## Opens the port on your router so people outside your network can join. Optional:
## not needed for LAN / same-PC testing, and many routers don't support it.
## UPnP lets a program ask the home router to forward a port to this PC automatically.
## Note: discover() can take a few seconds and freezes the game while it runs.
func upnp_setup(port: int) -> void:
	var upnp := UPNP.new()
	var discover_result := upnp.discover()
	if discover_result != UPNP.UPNP_RESULT_SUCCESS:
		push_warning("UPnP discovery failed (error %s) - forward port %d manually to play over the internet." % [discover_result, port])
		return
	if !(upnp.get_gateway() and upnp.get_gateway().is_valid_gateway()):
		push_warning("UPnP: no valid gateway found.")
		return
	# Forwards the game port only (the query port, game port + 100, is not opened).
	if upnp.add_port_mapping(port) != UPNP.UPNP_RESULT_SUCCESS:
		push_warning("UPnP: port mapping failed.")
		return
	print("UPnP OK! Join address: %s" % upnp.query_external_address())

extends Node
## Basic rules for the team modes (Team vs Team, Wave Survival) until their real rules exist.
## Right now it only does what a map needs for testing:
##  - spawns the health and ammo pickups at the level's PickupSpots markers (same as Death Match),
##  - keeps late joiners' pickups in sync with the server,
##  - runs the hidden CIGARETTE PACK event: one pack at a time appears at a random hidden spot
##    (Marker3D nodes named "Cigarettes1", "Cigarettes2"... under the level's PickupSpots node),
##    and a new one shows up somewhere else a while after it's taken.
## No score, timer or win condition yet - capture the point / flags / waves come later.
##
## Created by the level (multiplayer_test_scene.gd, _ensure_game_mode) on every peer and always
## named "GameMode", so the pickups' RPCs find the same node on every computer.

## Picks the pickup scene from the marker name (medkit, pills, big/small ammo, cigarettes).
const PickupCatalog = preload("res://Scenes/Pickups/pickup_catalog.gd")
## Seconds after the round starts before the first cigarette pack appears.
const CIG_FIRST_DELAY := 40.0
## Seconds after a pack is taken before the next one appears (at a different spot).
const CIG_RESPAWN := 75.0

var level: Node                 ## The level (set by the level before add_child).
## The level reads this to freeze players on a results screen; team modes have none yet.
var phase := "playing"

var _spots: Array = []          # [type, position] - same order on every peer
var _cig_indices: Array = []    # which Pickup<i> are cigarette packs
var _cig_next := CIG_FIRST_DELAY   # server: countdown to the next pack
var _cig_last := -1             # server: where the last pack was (the next one goes elsewhere)


## Everyone: spawn the pickups. They are named Pickup0, Pickup1, ... in marker order, which is
## the same on every peer, so the same name means the same pickup everywhere.
func _ready() -> void:
	_spots = _read_pickup_spots()
	for i in _spots.size():
		var pickup: Node3D = PickupCatalog.scene_for(_spots[i][0]).instantiate()
		pickup.name = "Pickup%d" % i
		pickup.position = _spots[i][1]
		add_child(pickup)
		if _spots[i][0] == "cigarettes":
			# Every pack starts hidden on every peer; the server reveals one later.
			_cig_indices.append(i)
			pickup.set_available_local(false)


## Pickup positions from the level's "PickupSpots" Marker3D children: [[type, position], ...].
## If the level has no "Cigarettes" markers, the mode's own hidden spots are added at the end.
func _read_pickup_spots() -> Array:
	var out := PickupCatalog.read_spots(level.get_node_or_null("PickupSpots"))
	if !out.any(func(e): return e[0] == "cigarettes"):
		for pos in _extra_cigarette_spots(): out.append(["cigarettes", pos])
	return out


## Hidden cigarette spots for maps without "Cigarettes" markers (a mode can override this). None by default.
func _extra_cigarette_spots() -> Array:
	return []


# --- Cigarette pack event (server decides, everyone sees) ------------------------------------

## Every frame. Modes with their own _process call _tick_cigarettes themselves.
func _process(delta: float) -> void:
	_tick_cigarettes(delta)


## Server: count down and reveal the next pack while the round is being played.
func _tick_cigarettes(delta: float) -> void:
	if _cig_indices.is_empty() or multiplayer.multiplayer_peer == null or !multiplayer.is_server(): return
	if phase != "playing": return
	for i in _cig_indices:
		if get_node("Pickup%d" % i).available: return   # one is out there already
	_cig_next -= delta
	if _cig_next > 0.0: return
	_cig_next = CIG_RESPAWN
	# A random spot, but not the same one as last time (if there is a choice).
	var choices := _cig_indices.filter(func(i): return i != _cig_last)
	if choices.is_empty(): choices = _cig_indices
	_cig_last = choices.pick_random()
	get_node("Pickup%d" % _cig_last)._set_available.rpc(true)


## Server (called by pickup.gd): someone grabbed the pack. Start the wait for the next one.
func on_cigarettes_taken(_pickup: Node, body: Node) -> void:
	_cig_next = CIG_RESPAWN
	_announce_cigarettes(str(body.get("player_name")))


## Tell everyone who lit up. Team vs Team shows a banner; the base modes have no HUD for it.
func _announce_cigarettes(_who: String) -> void:
	pass


## Server: someone joined. A late joiner's pickups all start "available", so tell them which
## ones are currently taken. (Bots have negative ids and live on the server - nothing to send.)
func register_player(id: int, _player_name: String, _class_name_text: String) -> void:
	if !multiplayer.is_server() or id <= 0 or id == multiplayer.get_unique_id(): return
	var states := []
	for i in _spots.size(): states.append(get_node("Pickup%d" % i).available)
	_sync_pickups.rpc_id(id, states)


## The level calls these; nothing to track without a scoreboard.
func unregister_player(_id: int) -> void: pass
func process_death(_victim_id: int, _killer_id: int, _assisters: Array = []) -> void: pass
func bind_local_player(_p: Node) -> void: pass


## Late joiner only: mark which pickups are currently taken (index i = node "Pickup<i>").
@rpc("authority", "reliable")
func _sync_pickups(states: Array) -> void:
	for i in mini(states.size(), _spots.size()):
		get_node("Pickup%d" % i).set_available_local(states[i])

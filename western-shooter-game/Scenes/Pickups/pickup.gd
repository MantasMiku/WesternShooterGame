extends Area3D
## Health, ammo or cigarette pickup. The server decides who gets it; everyone sees it vanish and
## come back.
##
## Used on the root (an Area3D) of the pickup scenes in Scenes/Pickups:
##   medkit_pickup.tscn (+100 HP), pills_pickup.tscn (+25 HP),
##   ammo_large_pickup.tscn (all spare ammo), ammo_small_pickup.tscn (a quarter of it),
##   cigarettes_pickup.tscn (the hidden event item, see receive_cigarettes in player_controller.gd).
## The game modes place them at the level's PickupSpots markers (pickup_catalog.gd picks the
## scene from the marker name), and the ammo box a dead player leaves behind is spawned by
## multiplayer_test_scene.gd (_spawn_drop, with single_use = true).
##
## Multiplayer:
##  - Every peer spins and bobs the model (_process) - that's just looks.
##  - Only the SERVER checks who is touching it, gives the item and runs the respawn timer.
##    Letting one peer decide avoids two players both grabbing the same pickup.
##  - The server sends the health/ammo to the lucky player's owner with an RPC, and tells
##    every peer to hide/show the pickup with the _set_available RPC.

## What this pickup gives.
enum Kind { HEALTH, AMMO, CIGARETTES }

@export var kind := Kind.HEALTH
## Health: fraction of the player's max health. Ammo: fraction of each gun's spare ammo.
## (@export_range limits the Inspector slider to 0.05 - 1.0.)
@export_range(0.05, 1.0) var amount := 0.5
## Health only: a fixed number of HP instead of a fraction (0 = use `amount`).
## The medkit gives 100, the pill bottle 25.
@export var heal_amount := 0
## False = the pickup never comes back by itself; something else (the cigarette event in
## team_basic.gd) decides when it shows up again.
@export var auto_respawn := true
## How high above the ground the model floats (it bobs 6 cm up and down around this).
@export var float_height := 0.12
## Seconds after being taken before it comes back.
@export var respawn_seconds := 20.0
## Dropped by a dead player: can be taken once (no respawn) and vanishes after `lifetime` seconds.
@export var single_use := false
@export var lifetime := 0.0

## Can it be picked up right now? (False while waiting to respawn.)
var available := true
## Seconds until it comes back (server only).
var _respawn_left := 0.0
## Animation clock for the spin and bob.
var _t := 0.0

## The model that spins; hidden while the pickup is taken.
@onready var visual: Node3D = $Visual


## Set up the physics: this Area3D doesn't need to be detected by anything (layer 0), but it
## detects bodies on layer 2, which is where the players are.
func _ready() -> void:
	collision_layer = 0
	collision_mask = 0b10   # players
	# Random start so pickups placed next to each other don't spin in perfect sync. TAU = 2*PI.
	_t = randf() * TAU
	# Map markers usually sit a bit above the floor; drop onto the ground so the pickup doesn't
	# hover. Every peer does the same ray against the same map, so they all end up in one place.
	_snap_to_ground.call_deferred()


## Moves the pickup straight down onto the floor below it (up to 3 m).
func _snap_to_ground() -> void:
	if !is_inside_tree(): return
	var from := global_position + Vector3.UP * 0.3
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * 3.3, 1)   # layer 1 = world
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if !hit.is_empty(): global_position = hit.position


## Every frame: animate on all peers; on the server also run the lifetime and respawn timers.
func _process(delta: float) -> void:
	# Spin and bob.
	_t += delta
	visual.rotation.y = _t * 1.2                       # 1.2 radians per second
	visual.position.y = float_height + sin(_t * 2.0) * 0.06   # bob 6 cm up and down
	# Below here: server only (multiplayer_peer is null when no game is running).
	if multiplayer.multiplayer_peer == null or !multiplayer.is_server(): return
	if single_use and lifetime > 0.0 and available:
		lifetime -= delta
		if lifetime <= 0.0:
			_set_available.rpc(false)   # nobody took it in time
			return
	if !available and auto_respawn:
		_respawn_left -= delta
		if _respawn_left <= 0.0:
			_set_available.rpc(true)


## Every physics frame on the server: check the players standing in the pickup.
func _physics_process(_delta: float) -> void:
	# Server only: hand it to the first player standing in it who can use it.
	if !available or multiplayer.multiplayer_peer == null or !multiplayer.is_server(): return
	for body in get_overlapping_bodies():
		if _try_give(body): return


## Try to give the pickup to `body`. Returns true if it was taken. (Server only.)
func _try_give(body: Node) -> bool:
	# Only living players (anything with receive_ammo is a PlayerController).
	if !body.has_method("receive_ammo") or body.is_dead: return false
	# The peer that controls this player - its health and ammo live there.
	var owner_id := body.get_multiplayer_authority()
	match kind:
		Kind.HEALTH:
			if body.health >= body.max_health: return false   # full health: leave it for someone else
			var hp := heal_amount if heal_amount > 0 else ceili(body.max_health * amount)
			body.receive_heal.rpc_id(owner_id, hp)
		Kind.AMMO:
			body.receive_ammo.rpc_id(owner_id, amount)
		Kind.CIGARETTES:
			# Still smoking or still paying for the last pack: leave it for someone else.
			if body.has_method("is_smoke_busy") and body.is_smoke_busy(): return false
			body.receive_cigarettes.rpc_id(owner_id)
			# Let the game mode announce it / schedule the next pack.
			var gm := get_parent()
			if gm and gm.has_method("on_cigarettes_taken"): gm.on_cigarettes_taken(self, body)
	_respawn_left = respawn_seconds
	_set_available.rpc(false)   # hide it for everyone
	return true


## Server -> everyone: show or hide the pickup.
## @rpc("authority", "call_local", "reliable"): only the server (the authority of this node)
## may send it, it runs on the server too, and it is guaranteed to arrive.
@rpc("authority", "call_local", "reliable")
func _set_available(value: bool) -> void:
	set_available_local(value)


## Show/hide the pickup on this peer only. Also called directly by deathmatch.gd to tell a
## player who just joined which pickups are currently taken.
func set_available_local(value: bool) -> void:
	available = value
	visual.visible = value
	# A dropped ammo box is gone for good once taken or expired.
	if single_use and !value:
		queue_free()

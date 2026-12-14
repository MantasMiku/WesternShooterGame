extends RefCounted
## Which pickup scene goes on which map marker. Shared by deathmatch.gd and team_basic.gd.
##
## Map makers put Marker3D nodes under the level's "PickupSpots" node. The marker's NAME picks
## the pickup (upper/lower case doesn't matter):
##   Medkit..., HealthLarge...        -> medkit, +100 HP
##   Pills..., HealthSmall...         -> pill bottle, +25 HP
##   AmmoLarge..., AmmoBig...         -> big ammo crate, refills all spare ammo (like TF2's large)
##   AmmoSmall...                     -> small ammo box, a quarter of spare ammo (like TF2's small)
##   Cigarettes..., Cigs...           -> the hidden cigarette pack event item
##   Health... / Ammo... (plain)      -> alternate big, small, big, small... in marker order,
##                                       so older maps get a mix without renaming anything.

const SCENES := {
	"medkit": preload("res://Scenes/Pickups/medkit_pickup.tscn"),
	"pills": preload("res://Scenes/Pickups/pills_pickup.tscn"),
	"ammo_large": preload("res://Scenes/Pickups/ammo_large_pickup.tscn"),
	"ammo_small": preload("res://Scenes/Pickups/ammo_small_pickup.tscn"),
	"cigarettes": preload("res://Scenes/Pickups/cigarettes_pickup.tscn"),
}


## Reads the markers under `holder` and returns [[type, position], ...] in marker order
## (the same order on every peer, which the Pickup0, Pickup1... names rely on).
static func read_spots(holder: Node) -> Array:
	var out := []
	if holder == null: return out
	var plain_health := 0
	var plain_ammo := 0
	for m in holder.get_children():
		if !(m is Node3D): continue
		var n := str(m.name).to_lower()
		var type := ""
		if n.begins_with("medkit") or n.begins_with("healthlarge") or n.begins_with("healthbig"): type = "medkit"
		elif n.begins_with("pill") or n.begins_with("healthsmall"): type = "pills"
		elif n.begins_with("ammolarge") or n.begins_with("ammobig"): type = "ammo_large"
		elif n.begins_with("ammosmall"): type = "ammo_small"
		elif n.begins_with("cig"): type = "cigarettes"
		elif n.begins_with("health"):
			type = "medkit" if plain_health % 2 == 0 else "pills"
			plain_health += 1
		elif n.begins_with("ammo"):
			type = "ammo_large" if plain_ammo % 2 == 0 else "ammo_small"
			plain_ammo += 1
		if type != "": out.append([type, m.global_position])
	return out


## Old two-kind names ("health", "ammo") used by hard-coded fallback spot lists.
static func scene_for(type: String) -> PackedScene:
	match type:
		"health": return SCENES.medkit
		"ammo": return SCENES.ammo_large
	return SCENES.get(type)

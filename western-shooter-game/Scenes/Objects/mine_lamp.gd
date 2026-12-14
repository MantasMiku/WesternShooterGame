@tool
extends Node3D
## A caged mine lamp hanging from the ceiling on a pipe, that really lights the room.
##
## Parts (see mine_lamp.tscn):
##  - Lamp: the lamp model from models/Mines (pulled out of Mines.fbx into
##    models/Mines/MineLamp/mine_lamp_mesh.tres). Its glass glows: the material uses
##    Lamp_Emissor.png as an emission map, so only the glass lights up, not the cage.
##  - Pipe: a thin rusty pipe from the top of the lamp up to the ceiling (length = `drop`).
##  - Light: a warm OmniLight3D inside the glass - this is what actually lights the walls.
##
## The scene's origin is the TOP of the pipe: put the lamp on the ceiling and set `drop` to
## how far down it should hang. Everything updates live in the editor (@tool).
## Far away lamps fade out and only nearby ones cast shadows.

## How far the lamp hangs below the ceiling (pipe length, metres).
@export_range(0.0, 10.0, 0.01, "suffix:m") var drop := 0.6:
	set(v): drop = v; _apply()
## Colour of the light.
@export var light_color := Color(1.0, 0.72, 0.45):
	set(v): light_color = v; _apply()
## Brightness of the light.
@export_range(0.0, 16.0, 0.05) var light_energy := 1.3:
	set(v): light_energy = v; _apply()
## How far the light reaches (metres).
@export_range(1.0, 40.0, 0.1, "suffix:m") var light_range := 9.0:
	set(v): light_range = v; _apply()
## Nearby lamps cast shadows (the cage and you). Turn off for lamps that don't need them.
@export var cast_shadows := true:
	set(v): cast_shadows = v; _apply()

@onready var _pipe: MeshInstance3D = $Pipe
@onready var _lamp: MeshInstance3D = $Lamp
@onready var _light: OmniLight3D = $Light


func _ready() -> void:
	_apply()


func _apply() -> void:
	if _light == null: return   # not in the tree yet (setters run while the scene loads)
	_pipe.visible = drop > 0.01
	(_pipe.mesh as CylinderMesh).height = maxf(drop, 0.01)
	_pipe.position.y = -drop * 0.5
	_lamp.position.y = -drop
	_light.position.y = -drop - 0.2   # inside the glass
	_light.light_color = light_color
	_light.light_energy = light_energy
	_light.omni_range = light_range
	_light.shadow_enabled = cast_shadows

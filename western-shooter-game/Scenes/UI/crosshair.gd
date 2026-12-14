extends Control
## Crosshair drawn in code, with a different shape for each kind of weapon:
##  - Rifles / revolvers (one bullet per shot): four lines around a gap. The gap is the gun's real
##    spread, so it opens up when spamming a gun with bloom (Sheriff's rifle) and closes again.
##  - Shotguns (several pellets): a circle the size of the pellet cone, plus a centre dot.
##  - Thrown dynamite: a dot with falling ticks underneath (it's lobbed in an arc).
##  - Medic's syringe darts: a small plus sign. Melee: a dot inside a small ring.
## Sizes are worked out from the weapon's spread and the camera's field of view, so what you see
## is where the shots can actually land.
##
## Created by hud.gd, which sets `weapon` whenever the held weapon changes. Purely visual.

const COLOR := Color(1, 1, 1, 0.9)
const OUTLINE := Color(0, 0, 0, 0.75)

var weapon: Node   ## The weapon in hand (null = plain dot).


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## Redraw every frame so the spread follows the bloom.
func _process(_delta: float) -> void:
	queue_redraw()


## Screen pixels from the centre for a cone of `degrees` (half-angle).
## tan(angle) / tan(half the vertical FOV) = fraction of half the screen height.
func _spread_px(degrees: float) -> float:
	var cam: Camera3D = get_viewport().get_camera_3d()
	var fov := cam.fov if cam else 75.0
	return tan(deg_to_rad(degrees)) / tan(deg_to_rad(fov) * 0.5) * size.y * 0.5


func _draw() -> void:
	var c := size * 0.5
	if weapon == null or !is_instance_valid(weapon):
		_dot(c, 2.0)
		return
	if weapon.has_method("bot_dart_lift") and weapon.has_method("is_self_use") and !weapon.is_self_use():
		_plus(c, 7.0, 2.0)                     # Medic darts
	elif weapon.has_method("is_self_use"):
		_dot(c, 2.0)                           # Medic self-injection (Death Match)
	elif weapon.has_method("bot_aim_lift"):
		_thrown(c)                             # dynamite
	elif weapon.get("melee_range") != null:
		_dot(c, 2.0)
		_ring(c, 9.0, 1.5)                     # melee
	elif weapon.get("pellet_count") != null and int(weapon.pellet_count) > 1:
		_ring(c, maxf(_spread_px(weapon.spread_degrees), 10.0), 1.5)   # shotgun cone
		_dot(c, 1.5)
	else:
		var spread: float = weapon.spread_degrees + float(weapon.get("_bloom") if weapon.get("_bloom") != null else 0.0)
		_cross(c, maxf(_spread_px(spread), 4.0), 7.0, 2.0)            # rifle / revolver


# --- Shapes (each drawn twice: dark outline, then white) ---------------------------------------

func _dot(c: Vector2, r: float) -> void:
	draw_circle(c, r + 1.0, OUTLINE)
	draw_circle(c, r, COLOR)


func _ring(c: Vector2, r: float, w: float) -> void:
	draw_arc(c, r, 0, TAU, 48, OUTLINE, w + 2.0, true)
	draw_arc(c, r, 0, TAU, 48, COLOR, w, true)


## Four lines starting `gap` pixels from the centre, each `length` long.
func _cross(c: Vector2, gap: float, length: float, w: float) -> void:
	for d in [Vector2.UP, Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT]:
		_line(c + d * gap, c + d * (gap + length), w)


func _plus(c: Vector2, half: float, w: float) -> void:
	_line(c + Vector2(-half, 0), c + Vector2(half, 0), w)
	_line(c + Vector2(0, -half), c + Vector2(0, half), w)


func _thrown(c: Vector2) -> void:
	_dot(c, 2.0)
	# Shrinking ticks below the centre hint at the arc the dynamite falls along.
	for i in 3:
		var y := c.y + 12.0 + i * 9.0
		var half := 9.0 - i * 2.5
		_line(Vector2(c.x - half, y), Vector2(c.x + half, y), 2.0)


func _line(a: Vector2, b: Vector2, w: float) -> void:
	draw_line(a, b, OUTLINE, w + 2.0)
	draw_line(a, b, COLOR, w)

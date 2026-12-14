extends Node3D
## Animation viewer: all four classes side by side on a test floor, with keys to trigger every
## body animation (humanoid_model.gd). Open Scenes/Debug/animation_viewer.tscn and press F6
## ("Run Current Scene"). Not part of the game - no network, no game mode.
##
## The characters are the real class scenes, spawned as frozen "bots" so they ignore your
## keyboard and mouse. Movement is faked with the body's `debug` overrides (a treadmill:
## they animate as if moving but stay in place), so you can watch a walk cycle up close.

const CLASSES := [
	["Medic", "res://Scenes/Medic/medic.tscn"],
	["Sheriff", "res://Scenes/Sheriff/sheriff.tscn"],
	["Bomber", "res://Scenes/Bomber/bomber.tscn"],
	["Gunslinger", "res://Scenes/Gunslinger/gunslinger.tscn"],
]
## Movement modes cycled with W: name, local velocity (m/s, -Z = forward).
const MOVES := [
	["Idle", Vector3.ZERO],
	["Walk", Vector3(0, 0, -4.5)],
	["Sprint", Vector3(0, 0, -10.0)],
	["Strafe right", Vector3(4.5, 0, 0)],
	["Strafe left", Vector3(-4.5, 0, 0)],
	["Backpedal", Vector3(0, 0, 4.0)],
	["Diagonal run", Vector3(3.5, 0, -6.0)],
]
## Gesture keys.
const GESTURE_KEYS := {KEY_Z: "wave", KEY_X: "tip_hat", KEY_V: "point", KEY_B: "cheer", KEY_N: "twirl"}

var _chars: Array = []        # the class players
var _bodies: Array = []       # their Humanoid nodes
var _sel := -1                # -1 = all, otherwise index into _chars
var _move := 0
var _crouch := false
var _jump_t := -1.0           # seconds into a fake jump (-1 = not jumping)
var _slow := false

# Orbit camera
var _cam: Camera3D
var _yaw := 0.0
var _pitch := 0.18
var _dist := 7.5
var _target := Vector3(0, 1.0, 0)
var _help: Label
var _status: Label


func _ready() -> void:
	_build_world()
	# Camera first, so it stays the current camera when the players' own cameras appear.
	_cam = Camera3D.new()
	_cam.fov = 60
	add_child(_cam)
	_cam.current = true
	_cam.cull_mask &= ~(1 << 18)   # skip other players' first-person guns (like the game camera)
	for i in CLASSES.size():
		var p: Node3D = load(CLASSES[i][1]).instantiate()
		p.name = str(-(i + 1))     # bot-style id: owned by "the server" (us), never by the keyboard
		p.set("is_bot", true)
		p.set("frozen", true)
		p.set("team", i % 2)
		p.position = Vector3(-3.6 + i * 2.4, 0.05, 0)
		p.rotation.y = PI          # face the camera
		add_child(p)
		_chars.append(p)
		_bodies.append(p.get_node("WorldModel/Humanoid"))
	_build_ui()


func _build_world() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	var sky := Sky.new()
	var sm := ProceduralSkyMaterial.new()
	sm.sky_top_color = Color(0.38, 0.55, 0.8)
	sm.sky_horizon_color = Color(0.85, 0.8, 0.7)
	sm.ground_horizon_color = Color(0.7, 0.6, 0.48)
	sm.ground_bottom_color = Color(0.35, 0.28, 0.2)
	sky.sky_material = sm
	e.background_mode = Environment.BG_SKY
	e.sky = sky
	e.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	e.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.environment = e
	add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 35, 0)
	sun.shadow_enabled = true
	sun.light_energy = 1.1
	add_child(sun)
	# Floor: a sandy checkerboard (helps judge foot placement and scale - squares are 1 m).
	var floor_body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(60, 1, 60)
	shape.shape = box
	floor_body.add_child(shape)
	floor_body.position.y = -0.5
	var mesh := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = box.size
	mesh.mesh = bm
	var img := Image.create(2, 2, false, Image.FORMAT_RGB8)
	img.set_pixel(0, 0, Color(0.78, 0.68, 0.5))
	img.set_pixel(1, 1, Color(0.78, 0.68, 0.5))
	img.set_pixel(1, 0, Color(0.7, 0.6, 0.43))
	img.set_pixel(0, 1, Color(0.7, 0.6, 0.43))
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = ImageTexture.create_from_image(img)
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.uv1_triplanar = true
	mat.uv1_scale = Vector3(0.5, 0.5, 0.5)
	mat.roughness = 0.95
	mesh.material_override = mat
	floor_body.add_child(mesh)
	add_child(floor_body)


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	_help = Label.new()
	_help.position = Vector2(16, 12)
	_help.add_theme_font_size_override("font_size", 15)
	_help.add_theme_constant_override("outline_size", 5)
	_help.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	_help.text = "\n".join([
		"ANIMATION VIEWER",
		"Tab  select character (all / one)      Right-drag or Left/Right  orbit,  wheel  zoom",
		"W  cycle movement   C  crouch   Space  jump   Up/Down  look up/down",
		"1-4  weapon slot   Left click  fire   R  reload",
		"H  hit flinch   K  death   L  reset/respawn   E  Medic call",
		"G  class taunt   Z wave   X tip hat   V point   B cheer   N twirl",
		"T  swap team colours   M  slow motion",
	])
	layer.add_child(_help)
	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 18)
	_status.add_theme_constant_override("outline_size", 6)
	_status.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	_status.add_theme_color_override("font_color", Color(1, 0.85, 0.45))
	layer.add_child(_status)


## The characters the keys act on right now.
func _selected() -> Array:
	return range(_chars.size()) if _sel < 0 else [_sel]


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
		_yaw -= event.relative.x * 0.008
		_pitch = clampf(_pitch + event.relative.y * 0.006, -0.2, 1.3)
	if event is InputEventMouseButton and event.pressed:
		match event.button_index:
			MOUSE_BUTTON_WHEEL_UP: _dist = maxf(1.5, _dist * 0.9)
			MOUSE_BUTTON_WHEEL_DOWN: _dist = minf(20.0, _dist * 1.1)
			MOUSE_BUTTON_LEFT: _for_each(func(i): _visual(i, 0))
	if !(event is InputEventKey) or !event.pressed or event.echo: return
	var key: int = event.physical_keycode
	if GESTURE_KEYS.has(key):
		_for_each(func(i): _bodies[i].play_gesture(GESTURE_KEYS[key]))
		return
	match key:
		KEY_TAB:
			_sel = _sel + 1 if _sel < _chars.size() - 1 else -1
		KEY_W:
			_move = (_move + 1) % MOVES.size()
		KEY_C:
			_crouch = !_crouch
		KEY_SPACE:
			if _jump_t < 0.0: _jump_t = 0.0
		KEY_UP, KEY_DOWN:
			var d := 0.2 if key == KEY_UP else -0.2
			_for_each(func(i): _chars[i].camera.rotation.x = clampf(_chars[i].camera.rotation.x + d, -1.3, 1.3))
		KEY_1, KEY_2, KEY_3, KEY_4:
			var slot := key - KEY_1
			_for_each(func(i): _chars[i].weapon_manager.select_weapon(slot))
		KEY_R:
			_for_each(func(i): _visual(i, 1))
		KEY_H:
			_for_each(func(i): _bodies[i].play_flinch())
		KEY_K:
			_for_each(func(i): _bodies[i].play_death())
		KEY_L:
			_for_each(func(i): _bodies[i].reset_pose())
		KEY_E:
			_for_each(func(i): _chars[i]._show_medic_call())
		KEY_G:
			_for_each(func(i): _bodies[i].play_gesture(_bodies[i].taunt_gesture()))
		KEY_T:
			for c in _chars:
				c.team = 1 - c.team
				c._apply_team_color()
		KEY_M:
			_slow = !_slow
			Engine.time_scale = 0.25 if _slow else 1.0


func _for_each(f: Callable) -> void:
	for i in _selected(): f.call(i)


## Plays the weapon's attack (0) or reload (1) visual + sound, like a real shot would.
func _visual(i: int, kind: int) -> void:
	var wm = _chars[i].weapon_manager
	if wm and wm.current_index >= 0: wm._sync_visual(wm.current_index, kind)


func _process(delta: float) -> void:
	# Feed the fake movement / crouch / jump to every body.
	var air := false
	var lift := 0.0
	if _jump_t >= 0.0:
		_jump_t += delta
		var t := _jump_t / 0.6
		if t >= 1.0: _jump_t = -1.0
		else:
			air = true
			lift = 4.0 * t * (1.0 - t) * 0.6     # a 0.6 m hop
	for i in _bodies.size():
		var b = _bodies[i]
		if !(_sel < 0 or _sel == i):
			continue
		b.debug = {"velocity": MOVES[_move][1], "crouch": 1.0 if _crouch else 0.0, "air": air}
		if b._dead <= 0.0: b.position = b._rest_xf.origin + Vector3.UP * lift
	# Orbit camera around everyone (or the selected character).
	var goal: Vector3 = Vector3(0, 1.0, 0) if _sel < 0 else _chars[_sel].global_position + Vector3(0, 1.0, 0)
	_target = _target.lerp(goal, 1.0 - exp(-6.0 * delta / maxf(Engine.time_scale, 0.01)))
	if Input.is_key_pressed(KEY_LEFT): _yaw += delta * 1.5 / Engine.time_scale
	if Input.is_key_pressed(KEY_RIGHT): _yaw -= delta * 1.5 / Engine.time_scale
	_cam.global_position = _target + Vector3(sin(_yaw) * cos(_pitch), sin(_pitch), cos(_yaw) * cos(_pitch)) * _dist
	_cam.look_at(_target)
	_status.position = Vector2(16, get_viewport().get_visible_rect().size.y - 40)
	var who: String = "All" if _sel < 0 else CLASSES[_sel][0]
	_status.text = "Selected: %s   |   Move: %s   |   Crouch: %s   |   Slow-mo: %s" % [
		who, MOVES[_move][0], "on" if _crouch else "off", "on" if _slow else "off"]

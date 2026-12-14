extends RefCounted
## Player settings (saved per PC in user://settings.cfg) and helpers to apply them.
## Use with:  const GameSettings = preload("res://Scripts/Global/game_settings.gd")
##
## This is not an autoload and is never added to a scene: everything here is `static`, so other
## scripts just preload the file and call GameSettings.get_value(...) etc. directly.
## Used by the main menu / settings screen (to show and change values), the level
## (player name, bot difficulty) and the local player (mouse sensitivity, FOV, auto reload).
## It runs on whichever computer calls it - settings are personal and are never sent over the network.
##
## "user://" is a per-user folder Godot picks for the game (on Windows something like
## %APPDATA%/Godot/app_userdata/<project name>/), so settings survive between runs.

## File the settings are saved in.
const PATH := "user://settings.cfg"
## Every setting and its value when the player hasn't changed it yet.
## Only keys listed here can be read with get_value().
const DEFAULTS := {
	"mouse_sensitivity": 5.0,   # shown as 1-15; the player uses this / 1000
	"fov": 75.0,                # degrees
	"master_volume": 80.0,      # percent
	"fullscreen": false,         # not used directly: see get_value() (fullscreen in exported games)
	"player_name": "",          # empty = use the computer's user name
	"bots": 0,                  # bots in a local game (add more from the menu or the Esc menu)
	"bot_difficulty": 1,        # 0 easy, 1 normal, 2 hard
	"auto_reload": true,        # reload by itself when empty or after you stop shooting
	"brightness": 1.0,          # 0.5-2.0, 1 = as the level was made (see apply_brightness)
	"graphics_quality": 2,      # 0 low, 1 medium, 2 high (see apply_graphics)
}

## Names shown in the menu for graphics_quality 0, 1, 2.
const QUALITY_NAMES := ["Low", "Medium", "High"]
## How many of the nearest lamps may cast shadows at each quality (used by render_optimizer.gd).
const SHADOW_LAMPS := [0, 4, 8]

# The loaded settings file, kept in memory so we don't read the disk every time.
# A static var is shared by every script that preloads this file.
static var _cfg: ConfigFile


## Returns the saved value of a setting, or its default from DEFAULTS.
## An empty player name is replaced by the computer's login name (or "Player").
static func get_value(key: String):
	_load()
	# ConfigFile stores values under "sections"; we keep everything in one called "settings".
	var value = _cfg.get_value("settings", key, DEFAULTS[key])
	# Fullscreen until the player changes it - but only in the exported game. Running from the
	# editor stays windowed so testing (and several copies for multiplayer) isn't a pain.
	if key == "fullscreen" and !_cfg.has_section_key("settings", key):
		return !OS.has_feature("editor")
	if key == "player_name" and str(value).strip_edges() == "":
		# USERNAME exists on Windows, USER on Linux/macOS.
		var n := OS.get_environment("USERNAME")
		if n == "": n = OS.get_environment("USER")
		return n if n != "" else "Player"
	return value


## Changes one setting and saves the file straight away.
static func set_value(key: String, value) -> void:
	reload()   # pick up changes another open copy of the game saved, so we don't overwrite them
	_cfg.set_value("settings", key, value)
	_cfg.save(PATH)


## Settings that belong to your own player (call on the local player only).
## Sensitivity is stored as a friendly 1-15 number; the player script wants a small radians-per-pixel value.
static func apply_to_player(player: Node) -> void:
	player.look_sensitivity = float(get_value("mouse_sensitivity")) / 1000.0
	player.camera.fov = float(get_value("fov"))
	player.auto_reload_enabled = bool(get_value("auto_reload"))
	apply_brightness()
	apply_graphics()
	install_hotkey()   # in case the level was started straight from the editor (no main menu)


## Settings for the whole game window.
static func apply_global() -> void:
	# Volume: percent -> 0..1 -> decibels on bus 0 (the "Master" audio bus).
	# linear_to_db(0) would be minus infinity, so use a tiny number instead and mute at 0 %.
	var vol := float(get_value("master_volume")) / 100.0
	AudioServer.set_bus_volume_db(0, linear_to_db(maxf(vol, 0.0001)))
	AudioServer.set_bus_mute(0, vol <= 0.0)
	# A dedicated server started with --headless has no window, so stop here.
	if DisplayServer.get_name() == "headless": return
	install_hotkey()
	var full: bool = get_value("fullscreen")
	var want := DisplayServer.WINDOW_MODE_FULLSCREEN if full else DisplayServer.WINDOW_MODE_WINDOWED
	# Only change the window when needed (changing it makes the screen flicker). If it's already
	# in *exclusive* fullscreen, that counts as fullscreen too, so leave it alone.
	if DisplayServer.window_get_mode() != want and !(full and DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN):
		DisplayServer.window_set_mode(want)


## Brightness setting, like the "make the dark areas visible" slider in most games.
## Changes the level's WorldEnvironment (on this computer only):
##  - exposure (overall brightness) is multiplied by the setting: 200 % = twice as bright;
##  - ambient light (the light in places no lamp reaches) is multiplied by the setting squared,
##    so dark corners brighten even more than lit areas (200 % = 4x the light in the dark).
## The level's own values are remembered the first time (as metadata on the Environment), so
## moving the slider back to 1 gives exactly the look the level was made with.
## Call it whenever a level is loaded and whenever the setting changes.
static func apply_brightness() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null: return
	var b := clampf(float(get_value("brightness")), 0.5, 2.0)
	for we in tree.root.find_children("*", "WorldEnvironment", true, false):
		var env: Environment = (we as WorldEnvironment).environment
		if env == null: continue
		if !env.has_meta("base_ambient"):
			env.set_meta("base_ambient", env.ambient_light_energy)
			env.set_meta("base_exposure", env.tonemap_exposure)
		env.ambient_light_energy = float(env.get_meta("base_ambient")) * b * b
		env.tonemap_exposure = float(env.get_meta("base_exposure")) * b


## Graphics quality (Low / Medium / High), on this computer only. What each level changes:
##                       High        Medium      Low
##   lamp shadows        8 nearest   4 nearest   none        (render_optimizer.gd reads SHADOW_LAMPS)
##   SSAO                on          off         off         (soft dark corners)
##   glow                on          on          off
##   sun/moon shadows    on          on          off
##   volumetric fog      full        full        half detail (kept on: the black voids are fog)
##   3D resolution       100 %       100 %       75 %, upscaled with AMD FSR 1
## Like apply_brightness(), the level's own values are remembered the first time (metadata),
## so High always gives exactly the look the level was made with.
## Call it whenever a level is loaded and whenever the setting changes.
static func apply_graphics() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null or DisplayServer.get_name() == "headless": return
	var q := clampi(int(get_value("graphics_quality")), 0, 2)
	for we in tree.root.find_children("*", "WorldEnvironment", true, false):
		var env: Environment = (we as WorldEnvironment).environment
		if env == null: continue
		if !env.has_meta("base_ssao"):
			env.set_meta("base_ssao", env.ssao_enabled)
			env.set_meta("base_glow", env.glow_enabled)
		env.ssao_enabled = bool(env.get_meta("base_ssao")) and q >= 2
		env.glow_enabled = bool(env.get_meta("base_glow")) and q >= 1
	for dl in tree.root.find_children("*", "DirectionalLight3D", true, false):
		if !dl.has_meta("base_shadow"): dl.set_meta("base_shadow", dl.shadow_enabled)
		dl.shadow_enabled = bool(dl.get_meta("base_shadow")) and q >= 1
	# Volumetric fog detail is one setting for the whole game (Godot's defaults are 64 x 64).
	if q >= 1: RenderingServer.environment_set_volumetric_fog_volume_size(64, 64)
	else: RenderingServer.environment_set_volumetric_fog_volume_size(32, 32)
	# 3D resolution of the main window (the HUD stays sharp: only the 3D scene is scaled).
	var vp := tree.root
	if q >= 1:
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		vp.scaling_3d_scale = 1.0
	else:
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR
		vp.scaling_3d_scale = 0.75
		vp.fsr_sharpness = 0.2


## How many lamps may cast shadows at the current quality.
static func shadow_lamp_budget() -> int:
	return SHADOW_LAMPS[clampi(int(get_value("graphics_quality")), 0, 2)]


## True if the game window is fullscreen right now (either kind of fullscreen).
static func is_fullscreen() -> bool:
	if DisplayServer.get_name() == "headless": return false
	var m := DisplayServer.window_get_mode()
	return m == DisplayServer.WINDOW_MODE_FULLSCREEN or m == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN


## Switches fullscreen on/off right away and saves the choice (F11, menu buttons).
static func set_fullscreen(on: bool) -> void:
	set_value("fullscreen", on)
	apply_global()


# Set once the F11 node has been added, so it's only ever added once per run.
static var _hotkey_installed := false

## Adds the F11 / Alt+Enter node (fullscreen_hotkey.gd) to the root of the scene tree.
## Called from apply_global() and apply_to_player(), so it exists however the game was started.
## call_deferred: the root can't take new children while a scene is still being set up.
static func install_hotkey() -> void:
	if _hotkey_installed or DisplayServer.get_name() == "headless": return
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null: return
	_hotkey_installed = true
	var node: Node = preload("res://Scripts/Global/fullscreen_hotkey.gd").new()
	node.name = "FullscreenHotkey"
	tree.root.add_child.call_deferred(node)


## Re-reads the file from disk (e.g. when the main menu opens).
static func reload() -> void:
	_cfg = null
	_load()


# Loads the file the first time it's needed. If it doesn't exist yet (first run), load() just
# fails quietly and we start with an empty ConfigFile, so every value falls back to DEFAULTS.
static func _load() -> void:
	if _cfg: return
	_cfg = ConfigFile.new()
	_cfg.load(PATH)

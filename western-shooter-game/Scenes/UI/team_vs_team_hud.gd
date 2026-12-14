extends Control
## HUD for Team vs Team - Capture the Point (team_vs_team.gd).
##  - Top centre: RED clock | point status | BLUE clock. A team's clock counts down while it owns
##    the point; the box in the middle shows who owns the point (colour), the capture progress
##    bar, CONTESTED / OVERTIME, and how many players of each team are on it.
##  - Under it: the phase (waiting / warm-up / match) and the match time left.
##  - Top right: kill feed in team colours. Middle: banners, countdown numbers, death screen.
##  - Tab (and the results screen): scoreboard with both teams side by side.
## Created in code by team_vs_team.gd (no .tscn). Only reads the game mode; never decides anything.

const THEME := preload("res://Scenes/UI/menu_theme.tres")
const GOLD := Color(0.98, 0.84, 0.55)
const TEXT := Color(0.96, 0.92, 0.84)
const OUTLINE := Color(0.08, 0.04, 0.02)
const FEED_SECONDS := 6.0

var game_mode: Node
var local_player: Node

var _clock := [null, null]        # RED / BLUE clock labels
var _clock_panel := [null, null]
var _point_label: Label
var _point_bar: ProgressBar
var _point_fill: StyleBoxFlat
var _point_panel: PanelContainer
var _point_style: StyleBoxFlat
var _phase: Label
var _me: Label
var _feed: VBoxContainer
var _banner: VBoxContainer
var _banner_title: Label
var _banner_text: Label
var _banner_tween: Tween
var _count: Label
var _last_count := -1
var _death: Control
var _death_title: Label
var _death_timer: Label
var _board: PanelContainer
var _board_title: Label
var _board_sub: Label
var _board_cols: HBoxContainer
var _t := 0.0


func _ready() -> void:
	theme = THEME
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	if !InputMap.has_action("scoreboard"):
		InputMap.add_action("scoreboard")
		var ev := InputEventKey.new()
		ev.physical_keycode = KEY_TAB
		InputMap.action_add_event("scoreboard", ev)
	_build()


func _label(font_size: int, color := TEXT, outline := 8, variation := &"") -> Label:
	var l := Label.new()
	if variation != &"": l.theme_type_variation = variation
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	l.add_theme_color_override("font_outline_color", OUTLINE)
	l.add_theme_constant_override("outline_size", outline)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


## A small dark box with a coloured border, used for the two clocks and the point status.
func _box(border: Color) -> Array:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.06, 0.03, 0.02, 0.72)
	sb.border_color = border
	sb.set_border_width_all(3)
	sb.set_corner_radius_all(6)
	sb.content_margin_left = 14
	sb.content_margin_right = 14
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	p.add_theme_stylebox_override("panel", sb)
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return [p, sb]


func _build() -> void:
	# --- Top centre: [RED clock] [point] [BLUE clock] + phase line ---
	var top := VBoxContainer.new()
	top.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	top.offset_left = -330
	top.offset_right = 330
	top.offset_top = 38   # below the "mode | class | team" line in the top-left corner
	top.grow_horizontal = Control.GROW_DIRECTION_BOTH
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_theme_constant_override("separation", 4)
	add_child(top)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 10)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_child(row)
	for team in [0, 1]:
		var b := _box(game_mode.TEAM_COLORS[team])
		_clock_panel[team] = b[0]
		_clock[team] = _label(34, game_mode.TEAM_COLORS[team], 8, &"HeadingLabel")
		_clock[team].custom_minimum_size = Vector2(120, 0)
		b[0].add_child(_clock[team])
	row.add_child(_clock_panel[0])
	var pb := _box(game_mode.NEUTRAL_UI_COLOR)
	_point_panel = pb[0]
	_point_style = pb[1]
	var pv := VBoxContainer.new()
	pv.add_theme_constant_override("separation", 2)
	pv.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_point_panel.add_child(pv)
	_point_label = _label(17, TEXT, 6)
	_point_label.custom_minimum_size = Vector2(200, 0)
	pv.add_child(_point_label)
	_point_bar = ProgressBar.new()
	_point_bar.show_percentage = false
	_point_bar.max_value = 1.0
	_point_bar.custom_minimum_size = Vector2(200, 10)
	_point_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0, 0, 0, 0.5)
	bg.set_corner_radius_all(3)
	_point_fill = StyleBoxFlat.new()
	_point_fill.bg_color = TEXT
	_point_fill.set_corner_radius_all(3)
	_point_bar.add_theme_stylebox_override("background", bg)
	_point_bar.add_theme_stylebox_override("fill", _point_fill)
	pv.add_child(_point_bar)
	row.add_child(_point_panel)
	row.add_child(_clock_panel[1])
	_phase = _label(15, TEXT, 6)
	_me = _label(16, TEXT, 6)
	top.add_child(_phase)
	top.add_child(_me)

	# --- Kill feed (top right) ---
	_feed = VBoxContainer.new()
	_feed.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_feed.offset_left = -440
	_feed.offset_right = -20
	_feed.offset_top = 16
	_feed.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_feed.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_feed)

	# --- Banner ---
	_banner = VBoxContainer.new()
	_banner.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_banner.offset_left = -500
	_banner.offset_right = 500
	_banner.offset_top = 170
	_banner.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner.modulate.a = 0.0
	add_child(_banner)
	_banner_title = _label(50, GOLD, 12, &"TitleLabel")
	_banner_text = _label(20, TEXT, 8)
	_banner.add_child(_banner_title)
	_banner.add_child(_banner_text)

	# --- Countdown numbers ---
	_count = _label(130, GOLD, 18, &"TitleLabel")
	_count.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_count.offset_left = -200
	_count.offset_right = 200
	_count.offset_top = -170
	_count.offset_bottom = -20
	_count.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_count.pivot_offset = Vector2(200, 75)
	_count.hide()
	add_child(_count)

	# --- Death screen ---
	_death = Control.new()
	_death.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_death.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_death.hide()
	add_child(_death)
	var shade := ColorRect.new()
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shade.color = Color(0.15, 0.0, 0.0, 0.35)
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_death.add_child(shade)
	var dbox := VBoxContainer.new()
	dbox.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	dbox.offset_left = -400
	dbox.offset_right = 400
	dbox.offset_top = -230
	dbox.grow_horizontal = Control.GROW_DIRECTION_BOTH
	dbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_death.add_child(dbox)
	_death_title = _label(48, Color(1, 0.4, 0.32), 12, &"TitleLabel")
	_death_timer = _label(20, TEXT, 8)
	dbox.add_child(_death_title)
	dbox.add_child(_death_timer)

	# --- Scoreboard (two team columns) ---
	_board = PanelContainer.new()
	_board.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_board.custom_minimum_size = Vector2(1000, 0)
	_board.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_board.grow_vertical = Control.GROW_DIRECTION_BOTH
	_board.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_board.hide()
	add_child(_board)
	var bbox := VBoxContainer.new()
	bbox.add_theme_constant_override("separation", 10)
	_board.add_child(bbox)
	_board_title = _label(34, GOLD, 10, &"TitleLabel")
	_board_sub = _label(16, Color(0.85, 0.68, 0.42), 0)
	bbox.add_child(_board_title)
	bbox.add_child(_board_sub)
	_board_cols = HBoxContainer.new()
	_board_cols.alignment = BoxContainer.ALIGNMENT_CENTER
	_board_cols.add_theme_constant_override("separation", 40)
	bbox.add_child(_board_cols)


# --- Called by the game mode ---------------------------------------------------------------

func refresh() -> void:
	if _board and _board.visible: _rebuild_scoreboard()


func show_banner(title: String, text: String) -> void:
	_banner_title.text = title
	_banner_text.text = text
	if _banner_tween: _banner_tween.kill()
	_banner.scale = Vector2.ONE * 1.3
	_banner.pivot_offset = _banner.size * 0.5
	_banner_tween = create_tween()
	_banner_tween.set_parallel()
	_banner_tween.tween_property(_banner, "modulate:a", 1.0, 0.2)
	_banner_tween.tween_property(_banner, "scale", Vector2.ONE, 0.3).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_banner_tween.chain().tween_property(_banner, "modulate:a", 0.0, 0.6).set_delay(2.6)


## One kill feed line, names in their team colours (gold if it's you).
func add_kill(killer_name: String, killer_team: int, victim_name: String, victim_team: int, assist_names := "") -> void:
	var line := RichTextLabel.new()
	line.bbcode_enabled = true
	line.fit_content = true
	line.scroll_active = false
	line.autowrap_mode = TextServer.AUTOWRAP_OFF
	line.custom_minimum_size = Vector2(420, 0)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_theme_font_size_override("normal_font_size", 17)
	line.add_theme_color_override("font_outline_color", OUTLINE)
	line.add_theme_constant_override("outline_size", 7)
	var v := "[color=#%s]%s[/color]" % [_team_hex(victim_team), victim_name]
	var body := "%s died" % v
	if killer_name != "":
		var who := killer_name if assist_names == "" else "%s + %s" % [killer_name, assist_names]
		body = "[color=#%s]%s[/color]  shot  %s" % [_team_hex(killer_team), who, v]
	line.text = "[right]%s[/right]" % body
	_feed.add_child(line)
	if _feed.get_child_count() > 6: _feed.get_child(0).queue_free()
	var t := line.create_tween()
	t.tween_interval(FEED_SECONDS)
	t.tween_property(line, "modulate:a", 0.0, 0.6)
	t.tween_callback(line.queue_free)


func show_death(killer_name: String, fell := false) -> void:
	if fell:
		_death_title.text = "KNOCKED OFF BY %s" % killer_name.to_upper() if killer_name != "" else "YOU FELL TO YOUR DEATH"
	else:
		_death_title.text = "SHOT BY %s" % killer_name.to_upper() if killer_name != "" else "YOU DIED"


func _team_hex(team: int) -> String:
	return (game_mode.TEAM_COLORS[team] if team in [0, 1] else TEXT).to_html(false)


static func _mmss(seconds: float) -> String:
	var t := int(ceil(seconds))
	return "%d:%02d" % [floori(t / 60.0), t % 60]


# --- Every frame -----------------------------------------------------------------------------

func _process(delta: float) -> void:
	if game_mode == null: return
	_t += delta
	var gm := game_mode
	var phase: String = gm.phase
	# Clocks (the owner's clock pulses while it runs).
	for team in [0, 1]:
		_clock[team].text = _mmss(gm.hold_left[team])
		var running: bool = gm.owner_team == team and phase == "playing"
		_clock_panel[team].modulate = Color(1, 1, 1, 1) if running else Color(0.75, 0.75, 0.75, 0.85)
		_clock[team].scale = Vector2.ONE * (1.0 + (0.04 * sin(_t * 6.0) if running else 0.0))
	# Point box: owner colour border, progress bar in the capturing team's colour.
	var owner_col: Color = gm.TEAM_COLORS[gm.owner_team] if gm.owner_team in [0, 1] else gm.NEUTRAL_UI_COLOR
	_point_style.border_color = owner_col
	var status := ""
	if phase != "playing":
		status = "POINT LOCKED"
	elif gm.overtime:
		status = "OVERTIME!"
	elif gm.contested:
		status = "CONTESTED"
	elif gm.cap_team in [0, 1] and gm.cap_progress > 0.0:
		status = "%s CAPTURING" % gm.TEAM_NAMES[gm.cap_team]
	elif gm.owner_team in [0, 1]:
		status = "%s HOLDS THE POINT" % gm.TEAM_NAMES[gm.owner_team]
	else:
		status = "POINT IS NEUTRAL"
	if phase == "playing" and (gm.on_point[0] > 0 or gm.on_point[1] > 0):
		status += "   %d v %d" % [gm.on_point[0], gm.on_point[1]]
	_point_label.text = status
	var blink: bool = gm.contested or gm.overtime
	_point_label.add_theme_color_override("font_color", GOLD if blink and int(_t * 4.0) % 2 == 0 else TEXT)
	_point_bar.value = gm.cap_progress
	_point_fill.bg_color = gm.TEAM_COLORS[gm.cap_team] if gm.cap_team in [0, 1] else TEXT

	var t := int(ceil(gm.time_left))
	match phase:
		"waiting": _phase.text = "WAITING FOR PLAYERS   -   both teams need someone"
		"countdown": _phase.text = "WARM-UP   |   MATCH STARTS IN %d" % t
		"playing": _phase.text = "CAPTURE THE POINT   |   %s left" % _mmss(gm.time_left)
		"results": _phase.text = "MATCH OVER"
	# Your team and score.
	var me_id := multiplayer.get_unique_id()
	if gm.stats.has(me_id):
		var s: Dictionary = gm.stats[me_id]
		_me.text = "Team %s   |   %d kills   %d assists   %d deaths   %d damage   %d captures" % [gm.TEAM_NAMES[s.team] if s.team in [0, 1] else "?", s.kills, s.assists, s.deaths, s.damage, s.caps]
		_me.add_theme_color_override("font_color", gm.TEAM_COLORS[s.team] if s.team in [0, 1] else TEXT)

	_update_countdown(phase, t)

	var dead: bool = local_player != null and is_instance_valid(local_player) and local_player.is_dead
	_death.visible = dead and phase != "results"
	if dead: _death_timer.text = "Respawning in %.1f" % local_player.get_respawn_time_left()

	var show_board := phase == "results" or Input.is_action_pressed("scoreboard")
	if show_board and !_board.visible: _rebuild_scoreboard()
	_board.visible = show_board
	if phase == "results":
		_board_title.text = "%s WINS!" % gm.TEAM_NAMES[gm.winner] if gm.winner in [0, 1] else "DRAW"
		_board_sub.text = "Next match in %d" % t
	elif _board.visible:
		_board_title.text = "SCOREBOARD"
		_board_sub.text = "Capture the Point   |   RED %s   -   BLUE %s" % [_mmss(gm.hold_left[0]), _mmss(gm.hold_left[1])]


func _update_countdown(phase: String, t: int) -> void:
	var show_it := phase == "countdown" and t <= 5 and t > 0
	_count.visible = show_it
	if !show_it:
		_last_count = -1
		return
	if t != _last_count:
		_last_count = t
		_count.text = str(t)
		_count.scale = Vector2.ONE * 1.6
		_count.modulate.a = 1.0
		var tw := create_tween().set_parallel()
		tw.tween_property(_count, "scale", Vector2.ONE, 0.3).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		tw.tween_property(_count, "modulate:a", 0.25, 0.9).set_delay(0.1)


## Two columns (RED | BLUE), each a grid: Player, Class, K, D, Caps. Your row in gold.
func _rebuild_scoreboard() -> void:
	for c in _board_cols.get_children(): c.queue_free()
	var me_id := multiplayer.get_unique_id()
	for team in [0, 1]:
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 6)
		_board_cols.add_child(col)
		var head := _label(24, game_mode.TEAM_COLORS[team], 8, &"HeadingLabel")
		head.text = "%s   %d kills" % [game_mode.TEAM_NAMES[team], game_mode.team_kills[team]]
		col.add_child(head)
		var grid := GridContainer.new()
		grid.columns = 7
		grid.add_theme_constant_override("h_separation", 14)
		grid.add_theme_constant_override("v_separation", 4)
		col.add_child(grid)
		for h in ["Player", "Class", "K", "A", "D", "Damage", "Caps"]:
			var l := _label(15, GOLD, 0)
			l.text = h
			grid.add_child(l)
		var ids: Array = game_mode.stats.keys().filter(func(id): return game_mode.stats[id].team == team)
		ids.sort_custom(func(a, b): return game_mode.stats[a].kills > game_mode.stats[b].kills)
		for id in ids:
			var s: Dictionary = game_mode.stats[id]
			var color := GOLD if id == me_id else TEXT
			for v in [s.name, s["class"], str(s.kills), str(s.assists), str(s.deaths), str(s.damage), str(s.caps)]:
				var l := _label(17, color, 0)
				l.text = v
				grid.add_child(l)

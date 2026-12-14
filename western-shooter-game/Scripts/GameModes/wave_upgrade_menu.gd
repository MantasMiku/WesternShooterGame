extends PanelContainer
## Wave Survival: the window of an upgrade terminal. wave_survival.gd makes it, fills it with
## build() + refresh() and listens to `buy`. It only shows things and asks - the server decides
## whether a purchase goes through (money, max level, owned already, standing at a terminal).
##
## Sections: a list of {title, rows = [{key, title, desc, color}]}. Each row gets a label on the
## right (level, "PASSIVE", ...) and a buy button.

signal buy(key: String)
signal closed

var _money: Label
var _rows := {}   # key -> {label: Label, button: Button}


func build(heading: String, sections: Array) -> void:
	name = "UpgradeMenu"
	set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	custom_minimum_size = Vector2(760, 0)
	grow_horizontal = Control.GROW_DIRECTION_BOTH
	grow_vertical = Control.GROW_DIRECTION_BOTH
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.03, 0.07, 0.04, 0.94)
	bg.border_color = Color(0.4, 0.95, 0.5)
	bg.set_border_width_all(2)
	bg.set_corner_radius_all(6)
	bg.set_content_margin_all(14)
	add_theme_stylebox_override("panel", bg)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	add_child(box)
	var title := _text(heading, 26, Color(0.55, 1.0, 0.6))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)
	_money = _text("", 19, Color(1, 0.85, 0.3))
	_money.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(_money)
	for sec: Dictionary in sections:
		box.add_child(HSeparator.new())
		box.add_child(_text(sec.title, 15, Color(0.6, 0.75, 0.6)))
		for r: Dictionary in sec.rows:
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", 12)
			var texts := VBoxContainer.new()
			texts.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			texts.add_theme_constant_override("separation", 0)
			texts.add_child(_text(r.title, 18, r.color))
			texts.add_child(_text(r.desc, 13, Color(0.8, 0.85, 0.8)))
			row.add_child(texts)
			var lbl := _text("", 15, Color.WHITE)
			lbl.custom_minimum_size.x = 120
			lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
			row.add_child(lbl)
			var b := Button.new()
			b.custom_minimum_size = Vector2(130, 32)
			b.add_theme_font_size_override("font_size", 17)
			var key: String = r.key
			b.pressed.connect(func(): buy.emit(key))
			row.add_child(b)
			box.add_child(row)
			_rows[key] = {label = lbl, button = b}
	box.add_child(HSeparator.new())
	var close := Button.new()
	close.text = "Close   [F / Esc]"
	close.custom_minimum_size = Vector2(0, 32)
	close.add_theme_font_size_override("font_size", 19)
	close.pressed.connect(func(): closed.emit())
	box.add_child(close)


## info: key -> {label: String, price: int (-1 = can't buy), done: String (button text then)}.
func refresh(money: int, info: Dictionary) -> void:
	_money.text = "Your money: $%d" % money
	for key in _rows:
		var r: Dictionary = _rows[key]
		var i: Dictionary = info.get(key, {})
		r.label.text = String(i.get("label", ""))
		var price := int(i.get("price", -1))
		var b: Button = r.button
		if price < 0:
			b.text = String(i.get("done", "MAX"))
			b.disabled = true
		else:
			b.text = "Buy  $%d" % price
			b.disabled = money < price


func _text(t: String, font_size: int, color: Color) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return l

extends PanelContainer

## The side panel of the world-doc editor ([code]gs_game_map_edit_world.gd[/code]): the map, what it holds, undo and redo, the selected item, its mode tags, the check overlay's findings, the last status line and the keys. Sized for 1080p (body [member font_size] px) on the right edge, clear of the crosshair and of the corners most HUDs use for health and ammo. It redraws on the editor's `changed` signal, never per frame.

const KEYS := [
	["Click", "select under the crosshair"],
	["P  C  L  N", "place spawn, control point, locker, entity"],
	["K", "next entity class (Shift: back)"],
	["M", "move to the crosshair"],
	["Arrows  PgUp  PgDn", "nudge (Shift: 1 m)"],
	["Q  E", "turn a spawn"],
	["T", "team / owner"],
	["X", "disable / enable"],
	["[  ]", "radius or volume size"],
	["1..9  0", "toggle mode tag, clear tags"],
	["V  ,  .", "check overlay, check mode"],
	["Ctrl+Z  Ctrl+Y", "undo, redo"],
	["Ctrl+S", "export edits (Shift: replace file)"],
	["Del", "remove"],
	["H", "hide these keys"],
]
const NBSP := " "
const BG := Color(0.06, 0.07, 0.09, 1.0)
const TITLE := Color(1.0, 0.85, 0.35)
const DIM := Color(0.72, 0.75, 0.8)
const ON := Color(0.35, 0.9, 0.45)
const BAD := Color(1.0, 0.42, 0.35)

## Body text size in px; titles are 4 px larger.
@export var font_size := 19
## Panel width in px at a 1080-line window.
@export var width := 540.0
## Check findings listed by message; 0 lists every one (the panel scrolls).
@export var finding_lines := 8

var editor: Node = null
var _box: VBoxContainer = null
var _labels: Dictionary = {}
var _key_grid: GridContainer = null


## Puts the panel on the right edge and follows [param world_editor] (a gs_game_map_edit_world.gd node).
func attach(world_editor: Node) -> void:
	editor = world_editor
	editor.connect(&"changed", redraw)
	redraw()


func _ready() -> void:
	name = "WorldEditPanel"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_RIGHT_WIDE)
	offset_left = -width - 16.0
	offset_right = -16.0
	offset_top = 16.0
	offset_bottom = -16.0
	# The outer panel only bounds the scroll; the dark card inside ends with its text.
	add_theme_stylebox_override(&"panel", StyleBoxEmpty.new())
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(scroll)
	var card := PanelContainer.new()
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	var style := StyleBoxFlat.new()
	style.bg_color = BG
	style.set_corner_radius_all(6)
	style.set_content_margin_all(14)
	card.add_theme_stylebox_override(&"panel", style)
	scroll.add_child(card)
	_box = VBoxContainer.new()
	_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_box.add_theme_constant_override(&"separation", 6)
	card.add_child(_box)
	for id in ["title", "counts", "history", "selected", "tags", "check", "findings", "status", "keys"]:
		var l := Label.new()
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		l.add_theme_font_size_override(&"font_size", font_size + (4 if id == "title" else 0))
		l.add_theme_color_override(&"font_outline_color", Color.BLACK)
		l.add_theme_constant_override(&"outline_size", 3)
		_box.add_child(l)
		_labels[id] = l
	_key_grid = GridContainer.new()
	_key_grid.columns = 2
	_key_grid.add_theme_constant_override(&"h_separation", 14)
	_key_grid.add_theme_constant_override(&"v_separation", 2)
	_box.add_child(_key_grid)
	for row: Variant in KEYS:
		var k := _key_label(str(row[0]), Color.WHITE)
		k.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		k.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		var d := _key_label(str(row[1]), DIM)
		d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		d.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_key_grid.add_child(k)
		_key_grid.add_child(d)
	_color("title", TITLE)
	_color("keys", DIM)
	if editor != null:
		redraw()


## The label of a section (title, counts, history, selected, tags, check, findings, status, keys), for tests.
func label(id: String) -> Label:
	return _labels.get(id) as Label


func redraw() -> void:
	if _box == null or editor == null:
		return
	var s: Dictionary = editor.call(&"summary")
	if not bool(s.get("open", false)):
		_text("title", "WORLD EDIT")
		_text("counts", "no world open")
		for id in ["history", "selected", "tags", "check", "findings"]:
			_text(id, "")
		_text("status", str(s.get("status", "")))
		_text("keys", "")
		_key_grid.visible = false
		return
	_text("title", "WORLD EDIT  %s%s" % [str(s["map"]), "  *" if int(s.get("edits", 0)) > 0 else ""])
	var c: Dictionary = s.get("counts", {})
	_text("counts", "spawns %d   points %d   volumes %d   entities %d" % [int(c.get("spawns", 0)), int(c.get("control_points", 0)), int(c.get("volumes", 0)), int(c.get("entities", 0))])
	_text("history", ("undo steps %d   redo steps %d   records edited %d   placing:" + NBSP + "%s") % [int(s.get("undo", 0)), int(s.get("redo", 0)), int(s.get("edits", 0)), str(s.get("entity_class", ""))])
	var sel: PackedStringArray = s.get("selected", PackedStringArray())
	var bad: PackedStringArray = s.get("bad_selected", PackedStringArray())
	var sel_text := "nothing selected" if sel.is_empty() else "\n".join(sel)
	if not bad.is_empty():
		sel_text += "\nfails: " + ", ".join(bad)
	_text("selected", sel_text)
	_color("selected", BAD if not bad.is_empty() else Color.WHITE)
	_text("tags", _tags_text(s))
	_color("tags", Color.WHITE if bool(s.get("tags_live", false)) else DIM)
	_check_text(s)
	_text("status", str(s.get("status", "")))
	_color("status", BAD if str(s.get("status", "")).contains("failed") else ON)
	var help := bool(s.get("help", true))
	_text("keys", "" if help else "H: keys")
	_key_grid.visible = help


## An item's readable name from its doc key ("spawns#1" -> "spawn 2 (blue)"), through the editor's [code]name_of[/code].
func _name(key: String) -> String:
	var list := key.get_slice("#", 0).get_slice("+", 0)
	return str(editor.call(&"name_of", list, key)) if editor.has_method(&"name_of") else key


func _tags_text(s: Dictionary) -> String:
	var parts := PackedStringArray()
	for t: Variant in s.get("tags", []) as Array:
		var tag := t as Dictionary
		var key := str(tag["key"])
		# non-breaking spaces keep "1 ffa [on]" on one line when the row wraps
		parts.append("%s%s%s" % [key + NBSP if not key.is_empty() else "", str(tag["tag"]), NBSP + "[on]" if bool(tag["on"]) else ""])
	var head := "modes: " if bool(s.get("tags_live", false)) else "modes (select a spawn): "
	return head + "   ".join(parts)


func _check_text(s: Dictionary) -> void:
	var mode := str(s.get("check_mode", ""))
	var mode_name := mode if not mode.is_empty() else "every mode"
	if not bool(s.get("check_on", false)):
		_text("check", "check overlay off (V)   checks: %s" % mode_name)
		_color("check", DIM)
		_text("findings", "")
		return
	var rules: Dictionary = s.get("rules", {})
	var findings: Array = s.get("findings", [])
	if findings.is_empty():
		_text("check", "check %s: clean" % mode_name)
		_color("check", ON)
	else:
		var parts := PackedStringArray()
		for rule: Variant in rules:
			parts.append("%s %d" % [str(rule), int(rules[rule])])
		_text("check", "check %s: %d findings\n%s" % [mode_name, findings.size(), "   ".join(parts)])
		_color("check", BAD)
	var lines := PackedStringArray()
	for f: Variant in findings:
		if finding_lines > 0 and lines.size() >= finding_lines:
			lines.append("... %d more" % (findings.size() - finding_lines))
			break
		var fd := f as Dictionary
		var fkey := str(fd.get("key", ""))
		var msg := str(fd.get("message", ""))
		var other := str(fd.get("other", ""))
		if not other.is_empty():
			msg = msg.replace(other, _name(other))
		lines.append(msg if fkey.is_empty() else "%s  %s" % [_name(fkey), msg])
	var skipped: PackedStringArray = s.get("skipped", PackedStringArray())
	if not skipped.is_empty():
		lines.append("skipped: " + ", ".join(skipped))
	_text("findings", "\n".join(lines))
	_color("findings", DIM)


## The key table as text (one row per line), for tests and logs.
func keys_text() -> String:
	var lines := PackedStringArray()
	for row: Variant in KEYS:
		lines.append("%s   %s" % [str(row[0]), str(row[1])])
	return "\n".join(lines)


func _key_label(text: String, c: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override(&"font_size", font_size)
	l.add_theme_color_override(&"font_color", c)
	l.add_theme_color_override(&"font_outline_color", Color.BLACK)
	l.add_theme_constant_override(&"outline_size", 3)
	return l


func _text(id: String, text: String) -> void:
	var l := _labels.get(id) as Label
	l.text = text
	l.visible = not text.is_empty()


func _color(id: String, c: Color) -> void:
	(_labels[id] as Label).add_theme_color_override(&"font_color", c)

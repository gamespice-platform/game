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
const BULLET := "\u2022 "
## The marker of a note row among the findings ("not checked ...", "... 3 more"), so it never reads as a wrap.
const NOTE := "\u2013"
const BG := Color(0.06, 0.07, 0.09, 1.0)
const TITLE := Color(1.0, 0.85, 0.35)
const DIM := Color(0.72, 0.75, 0.8)
const ON := Color(0.35, 0.9, 0.45)
const BAD := Color(1.0, 0.42, 0.35)

## Body text size in px; titles are 4 px larger.
@export var font_size := 19
## Panel width in px at a 1080-line window.
@export var width := 540.0
## Check findings listed by message; 0 lists every one (the panel scrolls). The fit always leaves room
## for this many rows, a note and a two-line check summary, so turning the check on (V) keeps the text size.
@export var finding_lines := 8
## The smallest body text size the panel shrinks to so everything fits the window's height; below
## that it scrolls. Equal to [member font_size] = never shrink.
@export var min_font_size := 14

var editor: Node = null
var _box: VBoxContainer = null
var _labels: Dictionary = {}
var _key_grid: GridContainer = null
## The check findings: a bullet column and a wrapping text column, so a wrapped finding's second line
## hangs under its own text instead of reading as another finding.
var _findings: GridContainer = null
var _card: PanelContainer = null
var _fitted := 0
var _fit_queued := false
var _open := false
var _comma_number := RegEx.create_from_string(", (?=[0-9])")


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
	_card = card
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
		if id == "findings":
			_findings = GridContainer.new()
			_findings.columns = 2
			_findings.add_theme_constant_override(&"h_separation", 6)
			_findings.add_theme_constant_override(&"v_separation", 2)
			_findings.visible = false
			_box.add_child(_findings)
			continue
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
	resized.connect(_queue_fit)
	resized.connect(_publish_rect)
	card.resized.connect(_publish_rect)
	if editor != null:
		redraw()


## The label of a section (title, counts, history, selected, tags, check, status, keys), for tests.
func label(id: String) -> Label:
	return _labels.get(id) as Label


## The findings as shown, one line per finding (bullet and text), for tests and logs.
func findings_text() -> String:
	var lines := PackedStringArray()
	var cells := _findings.get_children()
	for i in range(0, cells.size() - 1, 2):
		if not cells[i].is_queued_for_deletion():
			lines.append(((cells[i] as Label).text + " " + (cells[i + 1] as Label).text).strip_edges())
	return "\n".join(lines)


func redraw() -> void:
	if _box == null or editor == null:
		return
	var s: Dictionary = editor.call(&"summary")
	_open = bool(s.get("open", false))
	if not _open:
		_text("title", "WORLD EDIT")
		_text("counts", "no world open")
		for id in ["history", "selected", "tags", "check"]:
			_text(id, "")
		_set_findings(PackedStringArray())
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
		sel_text += "\nfails: " + ", ".join(_rules_named(bad))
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
	_queue_fit()


## The body text size in use after fitting to the height (see [member min_font_size]).
func fitted_font_size() -> int:
	return _fitted


## Fits once, after this frame's container sorts: a minimum size read right after a text, font or
## visibility change is the old layout's (frame 4 shrank to the smallest size with the keys hidden).
func _queue_fit() -> void:
	if _fit_queued:
		return
	_fit_queued = true
	_fit.call_deferred()


## Shrinks the text a pixel at a time, from [member font_size] down to [member min_font_size], until
## the card fits the panel's height, so the findings and the keys show together without scrolling.
## The height is worked out from the font, not read back from the containers: a wrapping label's
## minimum size follows its last laid-out width, and a grid that was hidden or just rebuilt has none,
## so reading it back made the size depend on whether H had been pressed (14 px one way, 16 the other).
## It is always measured with the key table shown and with room for [member finding_lines] findings,
## and with a three-line selection, so neither H, V nor selecting changes the text size.
func _fit() -> void:
	_fit_queued = false
	if _card == null or size.y <= 0.0:
		return
	var px := font_size
	while px > min_font_size and _needed_height(px) > size.y:
		px -= 1
	_fitted = px
	_font(px)


## The card's height at body size [param px] with the key table shown (the "H: keys" hint hidden),
## plus 8 px of slack for outlines and rounding.
func _needed_height(px: int) -> float:
	var font := get_theme_font(&"font", &"Label")
	var w := width - 28.0
	var reserve := _open and finding_lines > 0
	var line := font.get_height(px) + get_theme_constant(&"line_spacing", &"Label")
	var blocks := PackedFloat32Array()
	for id: String in _labels:
		var l := _labels[id] as Label
		var shown := l.visible and not l.text.is_empty()
		if id == "keys" or not (shown or (reserve and id == "check")):
			continue
		var th := _text_height(font, l.text, w, px + (4 if id == "title" else 0))
		var least := 0
		if reserve and id == "check":
			least = 4 # the check line with findings: a count and rule chips that may wrap to three lines
		elif _open and id == "selected":
			least = 3 # a selection's name, position and team: "nothing selected" must not grow the text
		blocks.append(maxf(th, least * line - get_theme_constant(&"line_spacing", &"Label")) if least > 0 else th)
	var found := _grid_heights(font, _findings, w, px, 6.0)
	if reserve:
		# room for finding_lines findings and a note, a quarter of them wrapping, whether V is on or not
		var room := (finding_lines + 1) * 1.25 * (font.get_height(px) + 2.0)
		found = PackedFloat32Array([maxf(room, found[0] if not found.is_empty() else 0.0)])
	blocks.append_array(found)
	if _open:
		blocks.append_array(_grid_heights(font, _key_grid, w, px, 14.0))
	var h := 28.0
	for b in blocks:
		h += b
	return h + 6.0 * maxf(0.0, blocks.size() - 1) + 8.0


## One block per grid: rows as tall as their wrapped second column, the first column as wide as its widest cell.
func _grid_heights(font: Font, grid: GridContainer, w: float, px: int, gap: float) -> PackedFloat32Array:
	var cells := grid.get_children().filter(func(c: Node) -> bool: return not c.is_queued_for_deletion())
	if cells.size() < 2:
		return PackedFloat32Array()
	var first := 0.0
	for i in range(0, cells.size() - 1, 2):
		first = maxf(first, font.get_string_size((cells[i] as Label).text, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x)
	var h := 0.0
	for i in range(0, cells.size() - 1, 2):
		h += maxf(_text_height(font, (cells[i] as Label).text, -1.0, px), _text_height(font, (cells[i + 1] as Label).text, w - first - gap, px))
	return PackedFloat32Array([h + 2.0 * (cells.size() / 2 - 1)])


## A wrapped Label's height: its line count at width [param w] (no wrap below 0) times the line height.
func _text_height(font: Font, text: String, w: float, px: int) -> float:
	if text.is_empty():
		return font.get_height(px)
	var flags := TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_ADAPTIVE
	var tall := font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, w, px, -1, flags).y
	var lines := maxi(1, roundi(tall / font.get_height(px)))
	return lines * font.get_height(px) + (lines - 1) * get_theme_constant(&"line_spacing", &"Label")


## Tells GameSpice Spawn's view where the card is, so no world label is drawn cut under it.
func _publish_rect() -> void:
	var view: Variant = editor.get(&"view") if editor != null else null
	if _card != null and view is Object and is_instance_valid(view) and (view as Object).has_method(&"set_screen_exclude"):
		(view as Object).call(&"set_screen_exclude", [_card.get_global_rect()] if is_visible_in_tree() else [])


func _font(px: int) -> void:
	for id: String in _labels:
		(_labels[id] as Label).add_theme_font_size_override(&"font_size", px + (4 if id == "title" else 0))
	for k in _key_grid.get_children():
		(k as Label).add_theme_font_size_override(&"font_size", px)
	for k in _findings.get_children():
		(k as Label).add_theme_font_size_override(&"font_size", px)


## An item's readable name from its doc key ("spawns#1" -> "spawn 2 (blue)"), through the editor's [code]name_of[/code].
func _name(key: String) -> String:
	var list := key.get_slice("#", 0).get_slice("+", 0)
	return str(editor.call(&"name_of", list, key)) if editor.has_method(&"name_of") else key


## A check rule's readable name ("enemy_sight" -> "enemy in sight") through GameSpice Spawn's
## [code]GSSpawnCheckView.rule_name[/code]; the id with spaces on an older addon.
func _rule(rule: String) -> String:
	var view: Variant = editor.get(&"view") if editor != null else null
	if view is Object and (view as Object).has_method(&"rule_name"):
		return str((view as Object).call(&"rule_name", rule))
	return rule.replace("_", " ")


func _rules_named(ids: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for r in ids:
		out.append(_rule(r))
	return out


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
		_set_findings(PackedStringArray())
		return
	var rules: Dictionary = s.get("rules", {})
	var findings: Array = s.get("findings", [])
	if findings.is_empty():
		_text("check", "check %s: clean" % mode_name)
		_color("check", ON)
	else:
		var parts := PackedStringArray()
		for rule: Variant in rules:
			# one chip never wraps inside: "enemy in sight 2"
			parts.append((_rule(str(rule)) + " " + str(int(rules[rule]))).replace(" ", NBSP))
		_text("check", "check %s: %d findings\n%s" % [mode_name, findings.size(), "   ".join(parts)])
		_color("check", BAD)
	var lines := PackedStringArray()
	for f: Variant in findings:
		if finding_lines > 0 and lines.size() >= finding_lines:
			lines.append("\t... %d more" % (findings.size() - finding_lines))
			break
		var fd := f as Dictionary
		var fkey := str(fd.get("key", ""))
		var msg := str(fd.get("message", ""))
		var other := str(fd.get("other", ""))
		if not other.is_empty():
			msg = msg.replace(other, _name(other).replace(" ", NBSP))
		# a distance stays with its unit and its word: "10 m away"
		msg = msg.replace(" m away", NBSP + "m" + NBSP + "away").replace(" m from", NBSP + "m from")
		# ...and with the name before it: "spawn 2 (blue), 10 m away" never leaves "10 m away" alone on a line
		msg = _comma_number.sub(msg, "," + NBSP, true)
		lines.append(msg if fkey.is_empty() else "%s %s" % [_name(fkey).replace(" ", NBSP), msg])
	var skipped: PackedStringArray = s.get("skipped", PackedStringArray())
	if not skipped.is_empty():
		lines.append("\tnot checked (no geometry): " + ", ".join(_rules_named(skipped)))
	_set_findings(lines)


## One row per line: a bullet and the wrapping text; a line starting with a tab is a note, marked with a dash.
func _set_findings(lines: PackedStringArray) -> void:
	for c in _findings.get_children():
		_findings.remove_child(c)
		c.queue_free()
	var px := _fitted if _fitted > 0 else font_size
	for line in lines:
		var plain := line.begins_with("\t")
		var b := _key_label(NOTE if plain else BULLET.strip_edges(), DIM)
		b.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		b.add_theme_font_size_override(&"font_size", px)
		var t := _key_label(line.trim_prefix("\t"), DIM)
		t.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		t.add_theme_font_size_override(&"font_size", px)
		_findings.add_child(b)
		_findings.add_child(t)
	_findings.visible = not lines.is_empty()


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

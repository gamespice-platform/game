extends RefCounted

## How the map editor looks: GameSpice UI's theme tokens, and the styles its builder leaves to the engine (lists, menus, check boxes, scroll bars). Loaded by path; without GameSpice UI every token falls back to the engine theme's own colour, so no editor file ever names one.

const THEME_SCRIPT := "res://addons/gs_ui/core/gs_ui_theme.gd"
## The canvas height one theme unit is drawn at.
const DESIGN_HEIGHT := 900.0

## GSUiTheme, or null.
var tokens: Resource = null
var unit := 1.0
var theme: Theme = null


## [param given] is a game's own GSUiTheme; null takes the family's default look.
func _init(given: Resource = null) -> void:
	tokens = given
	if tokens == null and ResourceLoader.exists(THEME_SCRIPT):
		tokens = (load(THEME_SCRIPT) as GDScript).call(&"default_theme")


static func unit_for(height: float) -> float:
	return clampf(height / DESIGN_HEIGHT, 0.8, 2.5)


func build(scale: float) -> Theme:
	unit = scale
	theme = tokens.call(&"build", scale) if tokens != null else Theme.new()
	_style_lists()
	_style_menus()
	_style_checks()
	_style_scrolls()
	_style_labels()
	return theme


## The token called [param token] ("accent", "text_dim").
func colour(token: StringName, alpha: float = 1.0) -> Color:
	var found: Variant = tokens.get(token) if tokens != null else null
	if tokens != null and not found is Color:
		push_error("GSUiTheme has no colour token called %s" % token)
	var out: Color = found if found is Color else ThemeDB.get_default_theme().get_color(&"font_color", &"Label")
	return Color(out, out.a * alpha)


## [method colour] for things told apart by colour alone (kinds of point, axes): without GameSpice UI each name gets its own hue.
func series(token: StringName) -> Color:
	return colour(token) if tokens != null else Color.from_hsv(float(str(token).hash() % 360) / 360.0, 0.7, 1.0)


func px(design: float) -> int:
	return maxi(1, int(round(design * unit)))


func text_size(less: int = 0) -> int:
	return px(float(tokens.get(&"font_size") if tokens != null else 15) - less)


func mono() -> Font:
	return tokens.call(&"table_font") if tokens != null else null


## A flat plate with the theme's chip corners.
func plate(fill: Color, line: Color = Color.TRANSPARENT, inset: float = 6.0) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = fill
	box.border_color = line
	box.set_border_width_all(1 if line.a > 0.0 else 0)
	box.set_corner_radius_all(px(float(tokens.call(&"chip_radius"))) if tokens != null else 0)
	box.set_content_margin_all(px(inset))
	box.content_margin_top = px(inset * 0.5)
	box.content_margin_bottom = px(inset * 0.5)
	return box


## A docked panel: the theme's background, square, with a hairline frame.
func dock() -> StyleBoxFlat:
	var box := plate(colour(&"background"), colour(&"outline"), 8.0)
	box.set_corner_radius_all(0)
	box.content_margin_top = px(8.0)
	box.content_margin_bottom = px(8.0)
	return box


func _hover() -> Color:
	return colour(&"row_hover") if tokens != null else colour(&"text", 0.07)


func _field() -> StyleBoxFlat:
	return plate(colour(&"field_fill") if tokens != null else colour(&"text", 0.05), colour(&"outline"))


func _style_lists() -> void:
	theme.set_stylebox(&"panel", &"ItemList", _field())
	theme.set_stylebox(&"focus", &"ItemList", StyleBoxEmpty.new())
	theme.set_stylebox(&"hovered", &"ItemList", plate(_hover()))
	var chip := plate(colour(&"accent", 0.2), colour(&"accent", 0.45))
	for state: StringName in [&"selected", &"selected_focus", &"hovered_selected", &"hovered_selected_focus"]:
		theme.set_stylebox(state, &"ItemList", chip)
	for state: StringName in [&"cursor", &"cursor_unfocused"]:
		theme.set_stylebox(state, &"ItemList", StyleBoxEmpty.new())
	theme.set_color(&"font_color", &"ItemList", colour(&"text_dim"))
	theme.set_color(&"font_hovered_color", &"ItemList", colour(&"text"))
	theme.set_color(&"font_selected_color", &"ItemList", colour(&"text"))
	theme.set_color(&"font_hovered_selected_color", &"ItemList", colour(&"text"))
	theme.set_color(&"guide_color", &"ItemList", colour(&"outline", 0.0))
	theme.set_font_size(&"font_size", &"ItemList", text_size(3))
	if mono() != null:
		theme.set_font(&"font", &"ItemList", mono())


func _style_menus() -> void:
	theme.set_stylebox(&"panel", &"PopupMenu", plate(colour(&"background"), colour(&"outline")))
	theme.set_stylebox(&"hover", &"PopupMenu", plate(_hover()))
	theme.set_color(&"font_color", &"PopupMenu", colour(&"text_dim"))
	theme.set_color(&"font_hover_color", &"PopupMenu", colour(&"text"))
	theme.set_color(&"font_disabled_color", &"PopupMenu", colour(&"text_faint"))
	theme.set_font_size(&"font_size", &"PopupMenu", text_size(3))
	for state: StringName in [&"normal", &"disabled"]:
		theme.set_stylebox(state, &"OptionButton", _field())
	for state: StringName in [&"hover", &"pressed", &"hover_pressed"]:
		theme.set_stylebox(state, &"OptionButton", plate(_hover(), colour(&"accent", 0.45)))
	theme.set_stylebox(&"focus", &"OptionButton", StyleBoxEmpty.new())


func _style_checks() -> void:
	# The engine's empty box is as dark as the panel, so a line round it is what shows it.
	for state: StringName in [&"normal", &"pressed", &"disabled"]:
		theme.set_stylebox(state, &"CheckBox", plate(colour(&"text", 0.0), colour(&"text_faint"), 3.0))
	theme.set_stylebox(&"focus", &"CheckBox", StyleBoxEmpty.new())
	for state: StringName in [&"hover", &"hover_pressed"]:
		theme.set_stylebox(state, &"CheckBox", plate(_hover(), colour(&"accent", 0.45), 3.0))
	theme.set_color(&"checkbox_checked_color", &"CheckBox", colour(&"accent"))
	theme.set_color(&"checkbox_unchecked_color", &"CheckBox", colour(&"text_dim"))


func _style_scrolls() -> void:
	for bar: StringName in [&"VScrollBar", &"HScrollBar"]:
		theme.set_stylebox(&"scroll", bar, plate(colour(&"text", 0.0), Color.TRANSPARENT, 3.0))
		theme.set_stylebox(&"scroll_focus", bar, StyleBoxEmpty.new())
		theme.set_stylebox(&"grabber", bar, plate(colour(&"text_faint", 0.5), Color.TRANSPARENT, 3.0))
		theme.set_stylebox(&"grabber_highlight", bar, plate(colour(&"text_dim", 0.7), Color.TRANSPARENT, 3.0))
		theme.set_stylebox(&"grabber_pressed", bar, plate(colour(&"accent", 0.7), Color.TRANSPARENT, 3.0))


## Small print: `MapEditSmall` (a value), `MapEditCaption` (a caption), `MapEditWarn` (unsaved, refused).
func _style_labels() -> void:
	var kinds := {&"MapEditSmall": &"text", &"MapEditCaption": &"text_dim", &"MapEditWarn": &"tag_warn"}
	for kind: StringName in kinds:
		theme.set_type_variation(kind, &"Label")
		theme.set_color(&"font_color", kind, colour(kinds[kind]))
		theme.set_font_size(&"font_size", kind, text_size(3))
	theme.set_type_variation(&"MapEditTitle", &"Label")
	theme.set_color(&"font_color", &"MapEditTitle", colour(&"accent"))
	theme.set_font_size(&"font_size", &"MapEditTitle", text_size(2))

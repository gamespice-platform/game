extends VBoxContainer

## The map editor's left dock: search, the kind and team filters, the object list and the palette of what a click places.

const Look := preload("gs_game_map_edit_look.gd")
const Model := preload("gs_game_map_edit_model.gd")

var look: Look = null
var model: Model = null
var search_box: LineEdit = null
var kind_box: OptionButton = null
var team_box: OptionButton = null
var list: ItemList = null
var palette: VBoxContainer = null
var count_label: Label = null
## Filters the palette; shown when it has more entries than [constant PALETTE_SEARCH_FROM].
var palette_search: LineEdit = null

const PALETTE_SEARCH_FROM := 12
## Design pixels of a palette picture.
const ICON := 40

var _ids := PackedStringArray()
var _filling := false


func setup(with_look: Look, with_model: Model) -> void:
	look = with_look
	model = with_model
	add_theme_constant_override(&"separation", look.px(6))
	search_box = LineEdit.new()
	search_box.placeholder_text = "Search objects"
	search_box.clear_button_enabled = true
	search_box.text = model.search
	search_box.text_changed.connect(_on_search)
	add_child(search_box)
	var filters := HBoxContainer.new()
	add_child(filters)
	kind_box = _build_filter(filters, _on_kind)
	team_box = _build_filter(filters, _on_team)
	count_label = Label.new()
	count_label.theme_type_variation = &"MapEditCaption"
	add_child(count_label)
	list = ItemList.new()
	list.select_mode = ItemList.SELECT_MULTI
	list.focus_mode = Control.FOCUS_NONE
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list.size_flags_stretch_ratio = 2.0
	list.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	list.multi_selected.connect(_on_multi_selected)
	list.empty_clicked.connect(_on_empty_clicked)
	add_child(list)
	var caption := Label.new()
	caption.theme_type_variation = &"MapEditTitle"
	caption.text = "PLACE"
	add_child(caption)
	palette_search = LineEdit.new()
	palette_search.placeholder_text = "Search palette"
	palette_search.clear_button_enabled = true
	palette_search.text_changed.connect(_filter_palette)
	add_child(palette_search)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(scroll)
	palette = VBoxContainer.new()
	palette.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	palette.add_theme_constant_override(&"separation", look.px(2))
	scroll.add_child(palette)
	model.changed.connect(refresh)
	model.tab_changed.connect(_on_tab)
	model.selection_changed.connect(show_selection)
	model.tool_changed.connect(show_brush)
	_on_tab()


func _build_filter(parent: Control, on_pick: Callable) -> OptionButton:
	var box := OptionButton.new()
	box.focus_mode = Control.FOCUS_NONE
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.clip_text = true
	box.item_selected.connect(on_pick)
	parent.add_child(box)
	return box


func _on_tab() -> void:
	for child in palette.get_children():
		palette.remove_child(child)
		child.queue_free()
	if model.active != null:
		for kind in model.active.kinds():
			var button := Button.new()
			button.text = str(kind["label"])
			button.tooltip_text = str(kind.get("hint", ""))
			button.icon = kind.get("icon") as Texture2D
			if button.icon != null:
				button.add_theme_constant_override(&"icon_max_width", look.px(ICON))
			button.clip_text = true
			button.toggle_mode = true
			button.focus_mode = Control.FOCUS_NONE
			button.alignment = HORIZONTAL_ALIGNMENT_LEFT
			button.set_meta(&"kind", str(kind["id"]))
			button.pressed.connect(model.set_brush.bind(str(kind["id"])))
			palette.add_child(button)
	palette_search.text = ""
	palette_search.visible = palette.get_child_count() > PALETTE_SEARCH_FROM
	show_brush()
	refresh()


func show_brush() -> void:
	for child in palette.get_children():
		(child as Button).set_pressed_no_signal(str(child.get_meta(&"kind")) == model.brush)


## Shows the entries whose name or hint has every word of [param text].
func _filter_palette(text: String) -> void:
	var words := text.to_lower().split(" ", false)
	for child in palette.get_children():
		var button := child as Button
		var about := ("%s %s" % [button.text, button.tooltip_text]).to_lower()
		var hit := true
		for word in words:
			hit = hit and about.contains(word)
		button.visible = hit


## Reads the rows again, keeping the scroll position.
func refresh() -> void:
	_filling = true
	_fill_filter(kind_box, "All kinds", model.values_of("kind"), model.kind_filter)
	_fill_filter(team_box, "All teams", model.values_of("team"), model.team_filter)
	var rows := model.rows()
	var at := list.get_v_scroll_bar().value
	list.clear()
	_ids.clear()
	for row in rows:
		var kind := str(row.get("kind", ""))
		var team := str(row.get("team", ""))
		var index := list.add_item("%-16s %s" % [row.get("name", row["id"]), kind if team.is_empty() else "%s %s" % [kind, team]])
		_ids.append(str(row["id"]))
		list.set_item_tooltip(index, str(row["id"]))
		if bool(row.get("disabled", false)):
			list.set_item_custom_fg_color(index, look.colour(&"text_faint"))
	count_label.text = "%d objects" % model.total() if rows.size() == model.total() else "%d of %d objects" % [rows.size(), model.total()]
	list.get_v_scroll_bar().set_deferred(&"value", at)
	_filling = false
	show_selection()


func _fill_filter(box: OptionButton, all: String, values: PackedStringArray, picked: String) -> void:
	box.clear()
	box.add_item(all)
	for value in values:
		box.add_item(value)
		if value == picked:
			box.select(box.item_count - 1)
	box.disabled = values.is_empty()


func show_selection() -> void:
	if _filling:
		return
	list.deselect_all()
	for object_id in model.selection:
		var index := _ids.find(object_id)
		if index >= 0:
			list.select(index, false)
	var main := _ids.find(model.primary())
	if main >= 0 and is_inside_tree():
		list.ensure_current_is_visible()


func _on_multi_selected(index: int, _on: bool) -> void:
	# The list reports a range one row at a time; read it once when it is done.
	if not _filling:
		_filling = true
		_take_selection.call_deferred(index)


func _take_selection(clicked: int) -> void:
	_filling = false
	var ids := PackedStringArray()
	for index in list.get_selected_items():
		if index != clicked:
			ids.append(_ids[index])
	if clicked < _ids.size() and list.is_selected(clicked):
		ids.append(_ids[clicked])
	model.select(ids)


func _on_empty_clicked(_at: Vector2, _button: int) -> void:
	model.select(PackedStringArray())


func _on_search(text: String) -> void:
	model.search = text
	refresh()


func _on_kind(index: int) -> void:
	model.kind_filter = "" if index <= 0 else kind_box.get_item_text(index)
	refresh()


func _on_team(index: int) -> void:
	model.team_filter = "" if index <= 0 else team_box.get_item_text(index)
	refresh()

extends RefCounted

## Builds the map editor's header (title, tabs, undo and file buttons) and its bottom bar (status, snap, grid, key hints), and keeps them up to date. The shell owns the actions.

const Look := preload("gs_game_map_edit_look.gd")
const Model := preload("gs_game_map_edit_model.gd")
const Files := preload("gs_game_map_edit_files.gd")
const GRIDS: Array[float] = [0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 4.0]
const FLAT_GRIDS: Array[float] = [1.0, 4.0, 8.0, 16.0, 32.0, 64.0]
const ANGLES: Array[float] = [1.0, 5.0, 15.0, 45.0, 90.0]
const KEYS := [["Click", "select, again: next behind"], ["Shift", "add to selection"], ["Drag", "move or box select"], ["Right click", "walk and aim"], ["Tab+Right click", "cursor"], ["V", "fly or walk"], ["Aim click", "place or select"], ["Wheel", "next item"],
	["Q E", "turn"], ["Arrows PgUp PgDn", "nudge"], ["M", "move to cursor"], ["G", "snap"], ["Ctrl+D", "duplicate"], ["Del", "delete"],
	["Ctrl+Z Y", "undo, redo"], ["Ctrl+S", "save"], ["Ctrl+F", "search"], ["H", "hide keys"]]

signal action(what: StringName)
signal import_from(path: String)

var look: Look = null
var model: Model = null
var map_id := ""
var header: PanelContainer = null
var footer: PanelContainer = null
var title_label: Label = null
var tabs: HBoxContainer = null
var status_label: Label = null
var hints: HFlowContainer = null
var snap_button: Button = null
var grid_box: OptionButton = null
var angle_box: OptionButton = null
## Action name -> its button.
var buttons: Dictionary[StringName, BaseButton] = {}
var _import_paths := PackedStringArray()


func setup(with_look: Look, with_model: Model, map: String) -> void:
	look = with_look
	model = with_model
	map_id = map
	_build_header()
	_build_footer()
	model.changed.connect(refresh)
	model.tab_changed.connect(refresh_tabs)
	model.tool_changed.connect(refresh)
	refresh_tabs()


func _build_header() -> void:
	header = PanelContainer.new()
	header.add_theme_stylebox_override(&"panel", look.dock())
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", look.px(6))
	header.add_child(row)
	title_label = Label.new()
	title_label.theme_type_variation = &"MapEditTitle"
	row.add_child(title_label)
	tabs = HBoxContainer.new()
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(tabs)
	for item: Array in [[&"undo", "Undo", "Ctrl+Z"], [&"redo", "Redo", "Ctrl+Y"], [&"save", "Save", "Ctrl+S"], [&"revert", "Revert", "Drop the unsaved changes"],
			[&"export", "Export", "Write a file and copy it to the clipboard"]]:
		_build_action(row, item[0], str(item[1]), str(item[2]))
	var import_button := MenuButton.new()
	import_button.text = "Import"
	import_button.flat = false
	import_button.tooltip_text = "Load an exported file, or what is on the clipboard"
	import_button.focus_mode = Control.FOCUS_NONE
	import_button.about_to_popup.connect(_on_import_menu)
	import_button.get_popup().index_pressed.connect(_on_import_picked)
	row.add_child(import_button)
	buttons[&"import"] = import_button
	_build_action(row, &"details", "Checks", "The map's counts, mode tags and check findings").toggle_mode = true
	_build_action(row, &"close", "Close", "Leave the editor")


func _build_action(parent: Control, what: StringName, text: String, hint: String) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = hint
	button.focus_mode = Control.FOCUS_NONE
	button.pressed.connect(func() -> void: action.emit(what))
	parent.add_child(button)
	buttons[what] = button
	return button


func _build_footer() -> void:
	footer = PanelContainer.new()
	footer.add_theme_stylebox_override(&"panel", look.dock())
	var rows := VBoxContainer.new()
	footer.add_child(rows)
	hints = HFlowContainer.new()
	hints.add_theme_constant_override(&"h_separation", look.px(14))
	rows.add_child(hints)
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", look.px(6))
	rows.add_child(row)
	status_label = Label.new()
	status_label.theme_type_variation = &"MapEditSmall"
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	row.add_child(status_label)
	snap_button = _build_action(row, &"snap", "Snap", "Snap to the grid and the angle (G)")
	snap_button.toggle_mode = true
	grid_box = _build_steps(row, FLAT_GRIDS if model.flat else GRIDS, "%s px" if model.flat else "%s m", _on_grid)
	angle_box = _build_steps(row, ANGLES, "%s deg", _on_angle)
	_build_action(row, &"keys", "Keys", "Show or hide the keys (H)").toggle_mode = true


func _build_steps(parent: Control, steps: Array[float], shape: String, on_pick: Callable) -> OptionButton:
	var box := OptionButton.new()
	box.focus_mode = Control.FOCUS_NONE
	for step in steps:
		box.add_item(shape % String.num(step))
	box.item_selected.connect(func(index: int) -> void: on_pick.call(steps[index]))
	parent.add_child(box)
	return box


func _on_grid(step: float) -> void:
	model.set_snap(true, step)


func _on_angle(step: float) -> void:
	model.angle = step
	model.set_snap(true)


func refresh_tabs() -> void:
	for child in tabs.get_children():
		tabs.remove_child(child)
		child.queue_free()
	for provider in model.providers:
		_build_tab(provider.id(), provider.title())
	for offer in model.offers:
		_build_tab(str(offer["id"]), str(offer["title"]))
	_refresh_hints()
	refresh()


func _build_tab(tab_id: String, text: String) -> void:
	var button := Button.new()
	button.text = text
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_NONE
	button.button_pressed = model.active != null and model.active.id() == tab_id
	button.set_meta(&"tab", tab_id)
	button.pressed.connect(_on_tab.bind(button, tab_id))
	tabs.add_child(button)


func _on_tab(button: Button, tab_id: String) -> void:
	button.set_pressed_no_signal(model.active != null and model.active.id() == tab_id)
	# The tabs are built again when one opens, which would free this button inside its own signal.
	model.open_tab.call_deferred(tab_id)


func _refresh_hints() -> void:
	for child in hints.get_children():
		hints.remove_child(child)
		child.queue_free()
	var all: Array[PackedStringArray] = []
	for row: Array in KEYS:
		all.append(PackedStringArray(row))
	if model.active != null:
		all.append_array(model.active.key_hints())
	for row in all:
		var pair := HBoxContainer.new()
		for i in 2:
			var part := Label.new()
			part.text = row[i]
			part.theme_type_variation = &"MapEditSmall" if i == 0 else &"MapEditCaption"
			pair.add_child(part)
		hints.add_child(pair)


func refresh() -> void:
	var on := model.active
	title_label.text = "MAP EDITOR  %s%s" % [map_id, " *" if model.any_dirty() else ""]
	title_label.tooltip_text = "Unsaved changes" if model.any_dirty() else ""
	(buttons[&"undo"] as Button).disabled = on == null or on.undo_count() == 0
	(buttons[&"redo"] as Button).disabled = on == null or on.redo_count() == 0
	(buttons[&"save"] as Button).disabled = on == null or not on.dirty()
	snap_button.set_pressed_no_signal(model.snap_on)
	(buttons[&"keys"] as Button).set_pressed_no_signal(hints.visible)
	grid_box.select((FLAT_GRIDS if model.flat else GRIDS).find(model.grid))
	angle_box.select(ANGLES.find(model.angle))


func say(text: String) -> void:
	status_label.text = text


func _on_import_menu() -> void:
	var menu := (buttons[&"import"] as MenuButton).get_popup()
	menu.clear()
	menu.add_item("From the clipboard")
	_import_paths = Files.found(map_id, model.active.id()) if model.active != null else PackedStringArray()
	for path in _import_paths:
		menu.add_item(path.get_file())


func _on_import_picked(index: int) -> void:
	import_from.emit("" if index == 0 else _import_paths[index - 1])

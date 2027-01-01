extends VBoxContainer

## The map editor's right dock: position, turn and size of the primary object, the provider's own properties, and what to do with the selection. A value typed with several objects selected is set on all of them, except a position or a size, which moves or resizes from the primary.

const Look := preload("gs_game_map_edit_look.gd")
const Model := preload("gs_game_map_edit_model.gd")
const Provider := preload("gs_game_map_edit_provider.gd")
const AXES := "xyz"

var look: Look = null
var model: Model = null
var heading: Label = null
var note: Label = null
var rows: VBoxContainer = null
var actions: HBoxContainer = null
## Row key -> the control that shows its value (LineEdit, CheckBox, OptionButton or Label).
var fields: Dictionary[String, Control] = {}

var _drawn := ""
var _values: Dictionary[String, Dictionary] = {}


func setup(with_look: Look, with_model: Model) -> void:
	look = with_look
	model = with_model
	add_theme_constant_override(&"separation", look.px(6))
	heading = _build_label("", &"MapEditTitle")
	heading.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(heading)
	note = _build_label("", &"MapEditCaption")
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(note)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(scroll)
	rows = VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rows.add_theme_constant_override(&"separation", look.px(3))
	scroll.add_child(rows)
	actions = HBoxContainer.new()
	add_child(actions)
	_build_button(actions, "Duplicate", "Ctrl+D", model.duplicate_selected)
	_build_button(actions, "Delete", "Del", model.remove_selected)
	model.changed.connect(refresh)
	model.selection_changed.connect(refresh)
	model.tab_changed.connect(refresh)
	refresh()


func _build_label(text: String, kind: StringName) -> Label:
	var out := Label.new()
	out.text = text
	out.theme_type_variation = kind
	return out


func _build_button(parent: Control, text: String, hint: String, action: Callable) -> Button:
	var out := Button.new()
	out.text = text
	out.tooltip_text = hint
	out.focus_mode = Control.FOCUS_NONE
	out.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	out.pressed.connect(func() -> void: action.call())
	parent.add_child(out)
	return out


## Every row of the primary object: the editor's own, then the provider's.
func wanted() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var spot: Dictionary = model.active.call(&"placement", model.primary()) if model.active != null and model.primary() != "" else {}
	if spot.is_empty():
		return out
	var pos: Vector3 = spot["pos"]
	for i in 2 if model.flat else 3:
		out.append({"key": "pos:%d" % i, "label": "Position %s" % AXES[i].to_upper(), "type": Provider.TYPE_NUMBER, "value": pos[i], "step": model.grid if model.grid > 0.0 else 0.1})
	if bool(spot.get("turns", false)):
		out.append({"key": "yaw", "label": "Turn (deg)", "type": Provider.TYPE_NUMBER, "value": float(spot["yaw"]), "step": model.angle})
	if bool(spot.get("resizes", false)):
		var extent: Vector3 = spot["size"]
		for i in 3:
			out.append({"key": "size:%d" % i, "label": "Size %s" % AXES[i].to_upper(), "type": Provider.TYPE_NUMBER, "value": extent[i], "step": model.grid if model.grid > 0.0 else 0.1, "min": 0.1})
	for own in model.active.properties(model.primary()):
		var row := own.duplicate()
		row["key"] = "own:" + str(own["key"])
		out.append(row)
	return out


## Shows the values again; the controls stay (with what is being typed) while the same object has the same rows.
func refresh() -> void:
	var list := wanted()
	var count := model.selection.size()
	heading.text = "PROPERTIES" if count == 0 else str(model.row(model.primary()).get("name", model.primary()))
	note.text = "Click an object, or pick one from the list." if count == 0 else ("%d selected: a change applies to all" % count if count > 1 else "")
	note.visible = not note.text.is_empty()
	actions.visible = count > 0
	var shape := model.primary()
	for row in list:
		shape += "|%s:%s" % [row["key"], row["type"]]
	if shape != _drawn:
		_drawn = shape
		_build_rows(list)
	for row in list:
		_values[str(row["key"])] = row
		_show(row)


func _build_rows(list: Array[Dictionary]) -> void:
	fields.clear()
	_values.clear()
	for child in rows.get_children():
		rows.remove_child(child)
		child.queue_free()
	for row in list:
		var key := str(row["key"])
		var line := HBoxContainer.new()
		var caption := _build_label(str(row["label"]), &"MapEditCaption")
		caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		caption.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		caption.tooltip_text = caption.text
		caption.mouse_filter = Control.MOUSE_FILTER_PASS
		line.add_child(caption)
		fields[key] = _build_field(line, key, row)
		rows.add_child(line)


func _build_field(line: HBoxContainer, key: String, row: Dictionary) -> Control:
	match str(row["type"]):
		Provider.TYPE_BOOL:
			var check := CheckBox.new()
			check.focus_mode = Control.FOCUS_NONE
			check.toggled.connect(func(on: bool) -> void: commit(key, on))
			line.add_child(check)
			return check
		Provider.TYPE_CHOICE:
			var pick := OptionButton.new()
			pick.focus_mode = Control.FOCUS_NONE
			pick.custom_minimum_size.x = look.px(130)
			pick.clip_text = true
			for option: Dictionary in row.get("options", []) as Array:
				pick.add_item(str(option["label"]))
			pick.item_selected.connect(func(index: int) -> void: commit(key, ((_values[key]["options"] as Array)[index] as Dictionary)["value"]))
			line.add_child(pick)
			return pick
		Provider.TYPE_INFO:
			var info := _build_label("", &"MapEditSmall")
			line.add_child(info)
			return info
	var number := str(row["type"]) == Provider.TYPE_NUMBER
	var edit := LineEdit.new()
	edit.custom_minimum_size.x = look.px(74 if number else 130)
	edit.select_all_on_focus = number
	edit.text_submitted.connect(func(_text: String) -> void: edit.release_focus())
	edit.focus_exited.connect(_on_left.bind(key, edit))
	if number:
		edit.alignment = HORIZONTAL_ALIGNMENT_RIGHT
		_build_step(line, key, "-", -1.0)
	line.add_child(edit)
	if number:
		_build_step(line, key, "+", 1.0)
	return edit


func _build_step(line: HBoxContainer, key: String, text: String, way: float) -> void:
	var button := _build_button(line, text, "", func() -> void:
		commit(key, float(_values[key]["value"]) + way * float(_values[key].get("step", 1.0))))
	button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER


func _on_left(key: String, edit: LineEdit) -> void:
	if fields.get(key) != edit or not _values.has(key):
		return
	var row := _values[key]
	if str(row["type"]) != Provider.TYPE_NUMBER:
		if edit.text != str(row["value"]):
			commit(key, edit.text)
		return
	if edit.text.is_valid_float() and not is_equal_approx(edit.text.to_float(), snappedf(float(row["value"]), 0.001)):
		commit(key, edit.text.to_float())
	else:
		_show(row)


func _show(row: Dictionary) -> void:
	var field: Control = fields[str(row["key"])]
	if field is CheckBox:
		(field as CheckBox).set_pressed_no_signal(bool(row["value"]))
	elif field is OptionButton:
		var options: Array = row.get("options", [])
		(field as OptionButton).select(-1)
		for i in options.size():
			if (options[i] as Dictionary)["value"] == row["value"]:
				(field as OptionButton).select(i)
	elif field is LineEdit:
		if not field.has_focus():
			(field as LineEdit).text = String.num(snappedf(float(row["value"]), 0.001)) if str(row["type"]) == Provider.TYPE_NUMBER else str(row["value"])
	else:
		(field as Label).text = str(row["value"])


## Stores a value of the row [param key]; a refused one goes back to what it was.
func commit(key: String, value: Variant) -> bool:
	var row: Dictionary = _values.get(key, {})
	var to: Variant = value
	if row.is_empty():
		return false
	if str(row["type"]) == Provider.TYPE_NUMBER:
		to = clampf(float(value), float(row.get("min", -INF)), float(row.get("max", INF)))
	var ok := _store(key, to)
	refresh()
	return ok


func _store(key: String, to: Variant) -> bool:
	if key.begins_with("own:"):
		return model.set_property(key.trim_prefix("own:"), to)
	var spot: Dictionary = model.active.call(&"placement", model.primary())
	if key == "yaw":
		return model.turn_by(float(to) - float(spot["yaw"]))
	var axis := int(key.get_slice(":", 1))
	var was: Vector3 = spot["pos" if key.begins_with("pos:") else "size"]
	var next := was
	next[axis] = float(to)
	return model.move_by(next - was) if key.begins_with("pos:") else model.place(model.primary(), {"size": next})

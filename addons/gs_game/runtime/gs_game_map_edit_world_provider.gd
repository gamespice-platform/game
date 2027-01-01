extends "gs_game_map_edit_provider.gd"

## The converted map's own objects (spawns, control points, regen volumes, entities) as a provider of the map editor, over the world-doc editor (gs_game_map_edit_world.gd). An object's id is "<list>/<key>". Edits stay in memory until [method save] writes the map's edits file.

const WorldEditor := preload("gs_game_map_edit_world.gd")
const Phys := preload("../core/gs_game_map_phys.gd")
const ENTITY := "entity:"
const TEAM_NAMES := {0: "any", 2: "red", 3: "blue"}
## Entity keys the position and turn rows already cover.
const PLACED_KEYS: PackedStringArray = ["origin", "angles"]

var editor: WorldEditor = null
## The undo count at the last save; -1 when a later edit dropped that state from the history.
var _saved_at := 0
var _quiet := false


func _init(over: WorldEditor = null) -> void:
	editor = over


func id() -> String:
	return "world"


func title() -> String:
	return "World"


func attach(with: Dictionary) -> void:
	super.attach(with)
	_saved_at = undo_count()
	editor.changed.connect(_on_changed)


func detach() -> void:
	if is_instance_valid(editor) and editor.changed.is_connected(_on_changed):
		editor.changed.disconnect(_on_changed)
	super.detach()


func set_shown(on: bool) -> void:
	if is_instance_valid(editor):
		editor.visible = on


func _on_changed() -> void:
	if _quiet:
		return
	if undo_count() < _saved_at and redo_count() == 0:
		_saved_at = -1
	status.emit(editor.status)
	changed.emit()


func _doc() -> RefCounted:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	return editor.doc if is_instance_valid(editor) else null


## Makes [param object_id] the one the world editor's own operations act on; false when it is gone.
func _aim(object_id: String) -> bool:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	var cut := object_id.find("/")
	if _doc() == null or cut < 0 or int(_doc().call(&"index_of", object_id.left(cut), object_id.substr(cut + 1))) < 0:
		return false
	editor.sel_list = object_id.left(cut)
	editor.sel_key = object_id.substr(cut + 1)
	return true


func _selected_id() -> String:
	return "%s/%s" % [editor.sel_list, editor.sel_key] if not editor.sel_key.is_empty() else ""


func kinds() -> Array[Dictionary]:
	var out: Array[Dictionary] = [
		{"id": "spawn", "label": "Spawn", "hint": "A player spawn; tag the modes it is for in the inspector"},
		{"id": "control_point", "label": "Control point", "hint": "A capture point with a radius"},
		{"id": "locker", "label": "Regen volume", "hint": "A resupply volume of a team"}]
	for entity_class in editor.entity_classes:
		out.append({"id": ENTITY + entity_class, "label": entity_class, "hint": "An entity of the class %s" % entity_class})
	return out


func rows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if _doc() == null:
		return out
	for list in WorldEditor.LISTS:
		for key: Variant in _doc().call(&"keys", list):
			var it: Dictionary = _doc().call(&"item", list, str(key))
			out.append({"id": "%s/%s" % [list, key], "name": editor.name_of(list, str(key)), "kind": str(WorldEditor.LIST_NAMES[list]),
				"team": _team_of(list, it), "pos": _base_of(list, it), "disabled": bool(it.get("disabled", false))})
	return out


func _team_of(list: String, it: Dictionary) -> String:
	match list:
		"control_points":
			return str(it.get("owner", ""))
		"entities", "props":
			return ""
	var team := str(editor._doc_script.call(&"team_of", it))
	return "" if team == "any" else team


func _base_of(list: String, it: Dictionary) -> Vector3:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	if list == "volumes":
		var box := _bounds(it)
		return box.get_center() - Vector3.UP * box.size.y * 0.5
	return editor._doc_script.call(&"position_of", list, it)


func _bounds(it: Dictionary) -> AABB:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	return editor._doc_script.call(&"bounds_of", it)


func placement(object_id: String) -> Dictionary:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	if not _aim(object_id):
		return {}
	var it := editor.selected_item()
	var out := {"pos": _base_of(editor.sel_list, it), "yaw": 0.0, "size": Vector3.ZERO, "turns": false, "resizes": false}
	match editor.sel_list:
		"spawns":
			out["yaw"] = float(it.get("yaw", 0.0))
			out["turns"] = true
		"control_points":
			var across := float(it.get("radius", 0.0)) * 2.0
			out["size"] = Vector3(across, 2.0, across)
			out["resizes"] = true
		"volumes":
			out["size"] = _bounds(it).size
			out["resizes"] = true
	return out


func outline(object_id: String) -> AABB:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	# A capture radius is far wider than the point: click on the point, not on the floor around it.
	if object_id.begins_with("control_points/"):
		return AABB(Vector3(-0.5, 0.0, -0.5), Vector3(1.0, 2.0, 1.0))
	if object_id.begins_with("entities/"):
		return AABB(Vector3(-0.35, 0.0, -0.35), Vector3(0.7, 0.7, 0.7))
	if object_id.begins_with("props/"):
		var it: Dictionary = editor.doc.call(&"item", "props", object_id.trim_prefix("props/"))
		var box := Phys.bounds_of(Phys.row_of(it))
		var at: Vector3 = editor._doc_script.call(&"position_of", "props", it)
		if box.has_volume():
			return AABB(box.position - at, box.size)
	return super.outline(object_id)


func place(object_id: String, to: Dictionary) -> bool:
	if not _aim(object_id):
		return false
	var list := editor.sel_list
	if list == "props":
		return false
	var it := editor.selected_item().duplicate(true)
	var fields := {}
	if to.has("size"):
		var size: Vector3 = (to["size"] as Vector3).max(Vector3.ONE * 0.1)
		if list == "control_points":
			var was := float(it.get("radius", 0.0)) * 2.0
			var across := size.x if absf(size.x - was) > absf(size.z - was) else size.z
			fields["radius"] = snappedf(across * 0.5, 0.0001)
		elif list == "volumes":
			fields["brushes"] = _scaled(it, size)
			it["brushes"] = fields["brushes"]
	if to.has("pos"):
		var at: Vector3 = to["pos"]
		if list == "volumes":
			at += Vector3.UP * _bounds(it).size.y * 0.5
		fields.merge(editor._doc_script.call(&"move_fields", list, it, at) as Dictionary, true)
	if to.has("yaw") and list == "spawns":
		fields["yaw"] = snappedf(fposmod(float(to["yaw"]), 360.0), 0.01)
	return editor._apply(fields, "placed")


## The volume's brush planes with its box made [param size] big, the middle of the base staying where it is.
func _scaled(it: Dictionary, size: Vector3) -> Array:
	var box := _bounds(it)
	var by := size / box.size.max(Vector3.ONE * 0.001)
	var base := box.get_center() - Vector3.UP * box.size.y * 0.5
	var brushes: Array = []
	for brush: Array in it.get("brushes", []) as Array:
		var planes: Array = []
		for q: Array in brush:
			var n := Vector3(float(q[0]), float(q[1]), float(q[2]))
			var turned := n / by
			var length := turned.length()
			var unit := turned / length
			planes.append([snappedf(unit.x, 0.00001), snappedf(unit.y, 0.00001), snappedf(unit.z, 0.00001),
				snappedf((float(q[3]) - n.dot(base)) / length + unit.dot(base), 0.00001)])
		brushes.append(planes)
	return brushes


func create(kind: String, pos: Vector3, facing: Vector3) -> String:
	var what := kind
	if kind.begins_with(ENTITY):
		what = "entity"
		editor.entity_index = maxi(editor.entity_classes.find(kind.trim_prefix(ENTITY)), 0)
	return _selected_id() if not editor.place(what, pos, facing).is_empty() else ""


func duplicate_object(object_id: String, pos: Vector3) -> String:
	if not _aim(object_id):
		return ""
	var list := editor.sel_list
	if list == "props":
		return ""
	var from := editor.selected_item().duplicate(true)
	# A new item comes from the document, so its key, index and name are free; the rest is copied over it.
	var made := ""
	match list:
		"spawns":
			made = create("spawn", pos, Vector3.FORWARD)
		"control_points":
			made = create("control_point", pos, Vector3.FORWARD)
		"volumes":
			made = create("locker", pos, Vector3.FORWARD)
		_:
			made = create(ENTITY + str(from.get("classname", "")), pos, Vector3.FORWARD)
	if made.is_empty():
		return ""
	var own := editor.selected_item()
	var fields := {}
	for field: String in from:
		if not field in ["id", "index", "order", "name", "targetname", "key"] and own.get(field) != from[field]:
			fields[field] = from[field]
	var at := pos
	if list == "volumes":
		at += Vector3.UP * _bounds(from).size.y * 0.5
	fields.merge(editor._doc_script.call(&"move_fields", list, from, at) as Dictionary, true)
	editor._apply(fields, "duplicated")
	return made


func remove(object_id: String) -> bool:
	return _aim(object_id) and editor.remove_selected()


func properties(object_id: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _aim(object_id):
		return out
	var it := editor.selected_item()
	out.append({"key": "classname", "label": "Class", "type": TYPE_INFO, "value": str(it.get("classname", editor.sel_list))})
	if editor.sel_list == "props":
		out.append({"key": "model", "label": "Model", "type": TYPE_INFO, "value": str(it.get("model", ""))})
		out.append_array(Phys.property_rows(it.get("phys"), it.has("stand_in")))
		return out
	out.append({"key": "enabled", "label": "Enabled", "type": TYPE_BOOL, "value": not bool(it.get("disabled", false))})
	match editor.sel_list:
		"spawns":
			out.append({"key": "team", "label": "Team", "type": TYPE_CHOICE, "value": str(editor._doc_script.call(&"team_of", it)), "options": _named(Array(WorldEditor.TEAMS))})
			var modes: PackedStringArray = editor._doc_script.call(&"modes_of", it)
			for tag in editor.mode_tags:
				out.append({"key": "mode:" + tag, "label": "Mode %s" % tag, "type": TYPE_BOOL, "value": modes.has(tag)})
		"control_points":
			out.append({"key": "owner", "label": "Owner", "type": TYPE_CHOICE, "value": str(it.get("owner", "")), "options": _named(Array(WorldEditor.OWNERS))})
			out.append({"key": "radius", "label": "Radius (m)", "type": TYPE_NUMBER, "value": float(it.get("radius", 0.0)), "step": 0.1, "min": 0.1})
			out.append({"key": "name", "label": "Name", "type": TYPE_TEXT, "value": str(it.get("name", ""))})
			out.append({"key": "order", "label": "Order", "type": TYPE_NUMBER, "value": float(it.get("order", 0)), "step": 1.0, "min": 0.0})
		"volumes":
			out.append({"key": "team", "label": "Team", "type": TYPE_CHOICE, "value": int(it.get("team", 0)), "options": _named(WorldEditor.VOLUME_TEAMS)})
		"entities":
			for field: String in ["targetname", "target"]:
				out.append({"key": field, "label": field.capitalize(), "type": TYPE_TEXT, "value": str(it.get(field, ""))})
			var own: Dictionary = it.get("keys", {})
			for key: String in own:
				if not key in PLACED_KEYS:
					out.append({"key": "keys:" + key, "label": key, "type": TYPE_TEXT, "value": str(own[key])})
	return out


func _named(values: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for v: Variant in values:
		var label := str(TEAM_NAMES.get(v, v)) if v is int else str(v)
		out.append({"value": v, "label": label if not label.is_empty() else "none"})
	return out


func set_property(object_id: String, key: String, value: Variant) -> bool:
	if not _aim(object_id):
		return false
	var it := editor.selected_item()
	if editor.sel_list == "props":
		return Phys.has_key(key) and editor.set_phys(Phys.edited(it.get("phys"), key, value))
	if key == "enabled":
		return bool(value) != bool(it.get("disabled", false)) or editor.toggle_disabled()
	if key.begins_with("mode:"):
		var tag := editor.mode_tags.find(key.trim_prefix("mode:"))
		var on := (editor._doc_script.call(&"modes_of", it) as PackedStringArray).has(key.trim_prefix("mode:"))
		return on == bool(value) or editor.toggle_tag(tag)
	if key.begins_with("keys:"):
		var own := (it.get("keys", {}) as Dictionary).duplicate(true)
		own[key.trim_prefix("keys:")] = str(value)
		return editor._apply({"keys": own}, key.trim_prefix("keys:"))
	var to: Variant = value
	if key in ["order", "team"] and (value is float or value is int):
		to = int(value)
	return editor._apply({key: to}, key)


func selection_changed(ids: PackedStringArray) -> void:
	if ids.is_empty() or not _aim(ids[ids.size() - 1]):
		editor.sel_list = ""
		editor.sel_key = ""
	_quiet = true
	editor._after_edit(editor.status, false)
	_quiet = false


## The world editor's own keys (P, C, L, N place; 1..9 mode tags; T team; X disable; V check). An object a key added is offered as the selection.
func handle_key(key: InputEventKey) -> bool:
	var before := _selected_id()
	# The shell frees the cursor, so a key that places or moves means the point under it.
	var centred := editor.aim_centre
	editor.aim_centre = false
	var used := editor.handle_key(key)
	editor.aim_centre = centred
	if used and _selected_id() != before:
		selection_wanted.emit(PackedStringArray([_selected_id()]) if not editor.sel_key.is_empty() else PackedStringArray())
	return used


func key_hints() -> Array[PackedStringArray]:
	var out: Array[PackedStringArray] = []
	for row: Array in [["P C L N", "place spawn, point, regen, entity"], ["K", "next entity class"], ["1..9 0", "mode tags, clear"],
			["T", "team"], ["X", "disable"], ["[ ]", "resize"], ["V , .", "check, its mode"]]:
		out.append(PackedStringArray(row))
	return out


func undo() -> bool:
	return undo_count() > 0 and editor.undo()


func redo() -> bool:
	return redo_count() > 0 and editor.redo()


func _history_count(which: StringName) -> int:
	return int((_doc().get(&"history") as Object).call(which)) if _doc() != null else 0


func undo_count() -> int:
	return _history_count(&"undo_count")


func redo_count() -> int:
	return _history_count(&"redo_count")


func dirty() -> bool:
	return undo_count() != _saved_at


func save() -> String:
	var res := editor.export_edits(false)
	if not bool(res["ok"]):
		return str(res["error"])
	var layers := GSGameMapLayers.current(editor.map_id)
	if layers != null and (layers.layer.count(GSGameMapLayer.MAP_PROPS) > 0 or layers.is_dirty()):
		var kept := layers.save()
		if not kept.ok:
			return kept.error.message
	_saved_at = undo_count()
	changed.emit()
	return ""


func revert() -> String:
	var to := maxi(_saved_at, 0)
	while undo_count() > to and undo():
		pass
	while undo_count() < to and redo():
		pass
	return "" if undo_count() == to else "could not undo every edit"


## The edits file: what earlier sessions saved, then this one's.
func export_text() -> String:
	if _doc() == null:
		return ""
	var session: Dictionary = editor._patch_script.call(&"diff", _doc())
	var both: Dictionary = WorldEditor.Export.merged(editor._patch_script, editor._raw_world, editor._earlier, session, false)
	return JSON.stringify(both["patch"], "\t") if str(both["error"]).is_empty() else ""


## Replaces the map's edits file with [param text] once it applies cleanly (the old file stays beside it as .bak), then opens the world again.
func import_text(text: String) -> String:
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary) or not ((parsed as Dictionary).get("ops") is Array):
		return "this is not a world edits file"
	var trial: Dictionary = editor._patch_script.call(&"apply", editor._raw_world.duplicate(true), parsed)
	var errors: PackedStringArray = trial.get("errors", PackedStringArray())
	if not errors.is_empty():
		return "; ".join(errors)
	var path := WorldEditor.Export.target_path(editor._patch_script, editor.world_path, editor.map_id)
	if FileAccess.file_exists(path) and DirAccess.copy_absolute(path, path + ".bak") != OK:
		return "cannot keep a copy of %s" % path
	var failed := WorldEditor.Export.write(editor._patch_script, path, parsed)
	if failed.is_empty():
		failed = editor.open(editor.world_path, editor.map_id)
	_saved_at = undo_count()
	changed.emit()
	return failed

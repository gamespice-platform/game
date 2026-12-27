extends "gs_game_map_edit_provider.gd"

## The spawn, weapon and zone points of the running map as a provider of the map editor, over gs-workbench's spawn editor (which writes every edit through the workbench's permit, rate limit and save). One instance per profile kind; they share one spawn editor, which edits one kind at a time, so each keeps its own undo steps while another is open.

const SPAWNS := "spawn"
const WEAPONS := "weapon_spawn"
const ZONES := "map_zone"
const FLAG := "flag"
const TITLES := {SPAWNS: "Spawns", WEAPONS: "Weapons", ZONES: "Zones"}

## GSWorkbenchSpawnEditor, duck-typed.
var editor: Node3D = null
var profile := SPAWNS
## What this kind had on its undo and redo stacks when another kind was opened.
var _kept_undo: Array = []
var _kept_redo: Array = []


func _init(over: Node3D = null, kind: String = SPAWNS) -> void:
	editor = over
	profile = kind


func id() -> String:
	return profile


func draws_area(_kind: String) -> bool:
	return id() == ZONES


func title() -> String:
	return str(TITLES.get(profile, profile.capitalize()))


func attach(with: Dictionary) -> void:
	super.attach(with)
	editor.connect(&"changed", _on_changed)


func detach() -> void:
	if is_instance_valid(editor) and editor.is_connected(&"changed", _on_changed):
		editor.disconnect(&"changed", _on_changed)
	super.detach()


## Opening the tab makes this the kind the spawn editor edits; leaving it keeps the history for later.
func set_shown(on: bool) -> void:
	if not is_instance_valid(editor):
		return
	editor.visible = on
	if not on:
		_kept_undo = (editor.get(&"_undo_steps") as Array).duplicate()
		_kept_redo = (editor.get(&"_redo_steps") as Array).duplicate()
		return
	if _live():
		return
	editor.call(&"set_profile_kind", profile)
	(editor.get(&"_undo_steps") as Array).assign(_kept_undo)
	(editor.get(&"_redo_steps") as Array).assign(_kept_redo)


func _live() -> bool:
	return is_instance_valid(editor) and str(editor.get(&"profile_kind")) == profile


func _points() -> Dictionary:
	return editor.get(&"points") if _live() else {}


func _on_changed(_id: String) -> void:
	if _live():
		changed.emit()


func kinds() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	# The window can rebuild its palette once more after the match freed the editor.
	if not is_instance_valid(editor):
		return out
	if profile == SPAWNS:
		out.append({"id": "spawn:", "label": "Spawn (any)", "hint": "A spawn any team may use"})
		for t in int(editor.get(&"team_count")):
			out.append({"id": "spawn:%d" % (t + 1), "label": "Spawn (team %d)" % (t + 1), "hint": "A spawn only team %d uses" % (t + 1)})
		for t in int(editor.get(&"team_count")):
			out.append({"id": "flag:%d" % (t + 1), "label": "Flag (team %d)" % (t + 1), "hint": "A team has one flag stand; placing it again moves it"})
		return out
	for name: Variant in _choices():
		out.append({"id": str(name), "label": str(name).capitalize()})
	return out


func _choices() -> Array:
	return editor.get(&"weapon_ids" if profile == WEAPONS else &"zone_ids")


func rows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var points := _points()
	for key: String in points:
		var e: Dictionary = points[key]
		var kind := SPAWNS
		match profile:
			WEAPONS:
				kind = str(e.get("weapon", ""))
			ZONES:
				kind = str(e.get("zone", ""))
			_:
				if str(e.get("kind", "")) == FLAG:
					kind = FLAG
		var team := str(e.get("team", ""))
		var tag := kind.capitalize() if team == "" else "%s T%s" % [kind.capitalize(), team]
		out.append({"id": key, "name": key, "kind": kind, "team": team, "tag": tag, "pos": _vector(e.get("pos")), "disabled": not bool(e.get("enabled", true))})
	return out


func placement(object_id: String) -> Dictionary:
	var e: Dictionary = _points().get(object_id, {})
	if e.is_empty():
		return {}
	var zone := profile == ZONES
	return {"pos": _vector(e.get("pos")), "yaw": rad_to_deg(float(e.get("yaw", 0.0))), "size": _vector(e.get("size"), editor.get(&"place_size")) if zone else Vector3.ZERO, "turns": true, "resizes": zone}


func outline(object_id: String) -> AABB:
	if profile == WEAPONS:
		return AABB(Vector3(-0.45, 0.0, -0.3), Vector3(0.9, 0.8, 0.6))
	return super.outline(object_id)


func place(object_id: String, to: Dictionary) -> bool:
	var ok := _live()
	if ok and to.has("pos"):
		ok = bool(editor.call(&"move_point", object_id, to["pos"]))
	if ok and to.has("yaw"):
		ok = bool(editor.call(&"edit", object_id, "yaw", deg_to_rad(float(to["yaw"]))))
	if ok and to.has("size"):
		ok = bool(editor.call(&"edit", object_id, "size", _list(to["size"])))
	return ok


func create(kind: String, pos: Vector3, facing: Vector3) -> String:
	if not _live():
		return ""
	var flat := Vector3(facing.x, 0.0, facing.z)
	var yaw := atan2(-flat.x, -flat.z) if flat.length() > 0.01 else 0.0
	if profile == SPAWNS:
		var parts := kind.split(":")
		return str(editor.call(&"add_point", pos, yaw, parts[1] if parts.size() > 1 else "", FLAG if parts[0] == FLAG else ""))
	editor.set(&"place_weapon" if profile == WEAPONS else &"place_zone", kind)
	return str(editor.call(&"add_point", pos, yaw))


func duplicate_object(object_id: String, pos: Vector3) -> String:
	var from: Dictionary = (_points().get(object_id, {}) as Dictionary).duplicate(true)
	# A team has one flag stand, so its copy would only move it.
	if from.is_empty() or str(from.get("kind", "")) == FLAG:
		return ""
	if profile != SPAWNS:
		editor.set(&"place_weapon" if profile == WEAPONS else &"place_zone", str(from.get("weapon", from.get("zone", ""))))
	var made := str(editor.call(&"add_point", pos, float(from.get("yaw", 0.0)), str(from.get("team", ""))))
	if made.is_empty():
		return ""
	var now: Dictionary = _points()[made]
	for key: String in from:
		if key != "pos" and now.get(key) != from[key]:
			editor.call(&"edit", made, key, from[key])
	return made


func remove(object_id: String) -> bool:
	return _live() and bool(editor.call(&"delete_point", object_id))


func properties(object_id: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var e: Dictionary = _points().get(object_id, {})
	if e.is_empty():
		return out
	out.append({"key": "enabled", "label": "Enabled", "type": TYPE_BOOL, "value": bool(e.get("enabled", true))})
	match profile:
		WEAPONS:
			out.append({"key": "weapon", "label": "Weapon", "type": TYPE_CHOICE, "value": str(e.get("weapon", "")), "options": _options(_choices())})
			out.append({"key": "respawn_sec", "label": "Respawn (s)", "type": TYPE_NUMBER, "value": float(e.get("respawn_sec", 20.0)), "step": 1.0, "min": 0.0})
		ZONES:
			out.append({"key": "zone", "label": "Zone", "type": TYPE_CHOICE, "value": str(e.get("zone", "")), "options": _options(_choices())})
			out.append({"key": "number", "label": "Number", "type": TYPE_NUMBER, "value": float(e.get("number", 0.0)), "step": 1.0})
			out.append({"key": "track", "label": "Track", "type": TYPE_NUMBER, "value": float(e.get("track", 0)), "step": 1.0, "min": 0.0})
		_:
			var flag := str(e.get("kind", "")) == FLAG
			var teams: Array = [] if flag else [""]
			for t in int(editor.get(&"team_count")):
				teams.append(str(t + 1))
			out.append({"key": "team", "label": "Team", "type": TYPE_CHOICE, "value": str(e.get("team", "")), "options": _options(teams)})
			if not flag:
				out.append({"key": "weight", "label": "Weight", "type": TYPE_NUMBER, "value": float(e.get("weight", 1.0)), "step": 0.5, "min": 0.0})
			out.append({"key": "tags", "label": "Tags", "type": TYPE_TEXT, "value": ", ".join(PackedStringArray(e.get("tags", []) as Array))})
	return out


func set_property(object_id: String, key: String, value: Variant) -> bool:
	if not _live():
		return false
	var to: Variant = value
	if key == "tags":
		to = Array(str(value).split(",", false)).map(func(tag: String) -> String: return tag.strip_edges())
	elif key == "track":
		to = int(value)
	return bool(editor.call(&"edit", object_id, key, to))


func selection_changed(ids: PackedStringArray) -> void:
	if _live():
		editor.call(&"select", ids[ids.size() - 1] if not ids.is_empty() else "")


func undo() -> bool:
	return _live() and bool(editor.call(&"undo"))


func redo() -> bool:
	return _live() and bool(editor.call(&"redo"))


func undo_count() -> int:
	return (editor.get(&"_undo_steps") as Array).size() if _live() else _kept_undo.size()


func redo_count() -> int:
	return (editor.get(&"_redo_steps") as Array).size() if _live() else _kept_redo.size()


func export_text() -> String:
	return JSON.stringify({"map": context.get("map_id", ""), "kind": profile, "points": _points()}, "\t")


## Points of the text are added or overwrite the one with their id; a point it does not name stays.
func import_text(text: String) -> String:
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary) or not ((parsed as Dictionary).get("points") is Dictionary):
		return "this is not an exported points file"
	var kind := str((parsed as Dictionary).get("kind", ""))
	if kind != profile:
		return "this file holds %s, not %s" % [str(TITLES.get(kind, kind)).to_lower(), title().to_lower()]
	var given: Dictionary = (parsed as Dictionary)["points"]
	for key: String in given:
		var spot: Variant = (given[key] as Dictionary).get("pos") if given[key] is Dictionary else null
		if not (spot is Array) or (spot as Array).size() != 3:
			return "point %s has no position" % key
	for key: String in given:
		var entry: Dictionary = given[key]
		var here := key
		if not _points().has(key):
			if profile != SPAWNS:
				editor.set(&"place_weapon" if profile == WEAPONS else &"place_zone", str(entry.get("weapon", entry.get("zone", ""))))
			here = str(editor.call(&"add_point", _vector(entry["pos"]), float(entry.get("yaw", 0.0)), str(entry.get("team", "")), str(entry.get("kind", ""))))
			if here.is_empty():
				return "point %s was refused" % key
		for field: String in entry:
			if (_points()[here] as Dictionary).get(field) != entry[field] and not bool(editor.call(&"edit", here, field, entry[field])):
				return "point %s was refused" % key
	return ""


static func _options(values: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for v: Variant in values:
		out.append({"value": v, "label": str(v) if str(v) != "" else "any"})
	return out


static func _vector(from: Variant, missing: Vector3 = Vector3.ZERO) -> Vector3:
	var a: Array = from if from is Array else []
	return Vector3(float(a[0]), float(a[1]), float(a[2])) if a.size() == 3 else missing


static func _list(v: Vector3) -> Array:
	return [v.x, v.y, v.z]

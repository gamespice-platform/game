extends "res://addons/gs_game/runtime/gs_game_map_edit_provider.gd"

## The map editor's Vehicles tab: vehicle spawn pads, saved beside the world document as
## `<id>.pads.json` (GameSpice Vehicle's gs_vehicle_pads.gd reads it). The game registers it
## and says which vehicles there are; without a world document or a vehicle there is no tab.
## A pad is {id, vehicle, pos, yaw, team, respawn_sec, abandon_sec, enabled, min_players,
## max_players, category}: GameSpice Vehicle's docs/pads.md. No class_name.
##
## [codeblock]
## var pads := VehiclePads.new(world_doc_fn, func() -> Array: return ["tank", "jet"])
## pads.teams_fn = func() -> Array: return ["red", "blue"]
## pads.applied.connect(running_pads.apply)
## mode.register_provider(pads)
## [/codeblock]

## The pads as they now are, after every edit, and the saved ones when the editor closes
## with edits it discards (not when the map has changed under it): what a running game puts in force.
signal applied(pads: Array)

const PADS := "vehicle_pads"
const FORMAT := "gs-vehicle-pads"
const USER_ROOT := "user://world_edits"
const TURN_STEP := 15.0
## A pad of this kind takes any enabled vehicle that fits its category and spot.
const RANDOM := "random"
const CATEGORIES := {"": "Automatic", "land": "Land", "water": "Boats",
	"air": "Aircraft", "any": "Anything that fits"}
const BOX := AABB(Vector3(-1.5, 0.0, -2.5), Vector3(3.0, 2.0, 5.0))

## func() -> String: the running map's world json, "" when it has none.
var world_doc_fn: Callable = Callable()
## func() -> Array: the vehicles a pad may hold, ids or {id, label}.
var vehicles_fn: Callable = Callable()
## func() -> Array: teams for the team choice, ids or {id, label}; unset leaves a text field.
var teams_fn: Callable = Callable()
## How many edits undo goes back; 0 keeps them all.
var undo_steps: int = 200
## func() -> bool: whether this player may edit the map now.
var may_fn: Callable = Callable()

var _pads: Array[Dictionary] = []
var _undo: Array[String] = []
var _redo: Array[String] = []
var _saved := "[]"
var _doc := ""
# Vehicle id -> label while attached: asking the game may read every provider's catalogue.
var _labels: Dictionary = {}


func _init(world_doc: Callable = Callable(), vehicles: Callable = Callable(), may: Callable = Callable()) -> void:
	world_doc_fn = world_doc
	vehicles_fn = vehicles
	may_fn = may


func id() -> String:
	return PADS


func title() -> String:
	return "Vehicles"


func refuse_reason() -> String:
	if may_fn.is_valid() and not bool(may_fn.call()):
		return "Placing vehicles needs the map editing permission."
	if _world_doc().is_empty():
		return "This map has no world document."
	if _vehicles().is_empty():
		return "No vehicles are installed."
	return ""


func attach(with: Dictionary) -> void:
	context = with
	_doc = _world_doc()
	_labels = _offered()
	_pads = _read(_doc)
	_saved = JSON.stringify(_pads)
	_undo.clear()
	_redo.clear()


func detach() -> void:
	if dirty() and _world_doc() == _doc:
		var kept: Array = JSON.parse_string(_saved)
		applied.emit(kept)
	context = {}
	_pads.clear()
	_undo.clear()
	_redo.clear()
	_saved = "[]"
	_doc = ""
	_labels = {}


## A copy of the pads being edited.
func list() -> Array[Dictionary]:
	return _pads.duplicate(true)


func kinds() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var labels := _vehicles()
	for vehicle: String in labels:
		out.append({"id": vehicle, "label": labels[vehicle], "hint": vehicle})
	return out


func rows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var labels := _vehicles()
	for pad in _pads:
		var vehicle := str(pad["vehicle"])
		out.append({"id": str(pad["id"]), "name": "%s pad%s" % [labels.get(vehicle, vehicle), _range(pad)], "kind": vehicle,
			"team": str(pad["team"]), "pos": _pos(pad), "disabled": not bool(pad["enabled"]) or not labels.has(vehicle)})
	return out


func placement(object_id: String) -> Dictionary:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	var at := _index(object_id)
	if at < 0:
		return {}
	return {"pos": _pos(_pads[at]), "yaw": float(_pads[at]["yaw"]), "size": Vector3.ZERO, "turns": true, "resizes": false}


func outline(_object_id: String) -> AABB:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	return BOX


func place(object_id: String, to: Dictionary) -> bool:
	var at := _index(object_id)
	if at < 0:
		return false
	var pad := _pads[at].duplicate()
	if to.has("pos"):
		pad["pos"] = _arr(to["pos"])
	if to.has("yaw"):
		pad["yaw"] = snappedf(wrapf(float(to["yaw"]), -180.0, 180.0), 0.001)
	return _replace(at, pad)


func create(kind: String, pos: Vector3, facing: Vector3) -> String:
	if not _vehicles().has(kind):
		return ""
	var yaw := 0.0
	if Vector2(facing.x, facing.z).length_squared() > 0.0001:
		yaw = snappedf(rad_to_deg(atan2(-facing.x, -facing.z)), TURN_STEP)
	return _add({"vehicle": kind, "pos": _arr(pos), "yaw": yaw, "team": "",
		"respawn_sec": 30.0, "abandon_sec": 60.0, "enabled": true,
		"min_players": 0.0, "max_players": 0.0, "category": ""})


func duplicate_object(object_id: String, pos: Vector3) -> String:
	var at := _index(object_id)
	if at < 0:
		return ""
	var pad := _pads[at].duplicate()
	pad["pos"] = _arr(pos)
	return _add(pad)


func remove(object_id: String) -> bool:
	var at := _index(object_id)
	if at < 0:
		return false
	_step()
	_pads.remove_at(at)
	_tell()
	return true


func properties(object_id: String) -> Array[Dictionary]:
	var at := _index(object_id)
	if at < 0:
		return []
	var pad := _pads[at]
	var labels := _vehicles()
	var vehicle := str(pad["vehicle"])
	if not labels.has(vehicle):
		labels = labels.duplicate()
		labels[vehicle] = "%s (not installed)" % vehicle
	var vehicles: Array[Dictionary] = []
	for v: String in labels:
		vehicles.append({"value": v, "label": labels[v]})
	var team := {"key": "team", "label": "Team", "type": TYPE_TEXT, "value": str(pad["team"])}
	if teams_fn.is_valid():
		var teams: Array[Dictionary] = [{"value": "", "label": "Anyone"}]
		var known := _labelled(teams_fn)
		var now := str(pad["team"])
		if not now.is_empty() and not known.has(now):
			known[now] = "%s (not in this game)" % now
		for t: String in known:
			teams.append({"value": t, "label": known[t]})
		team["type"] = TYPE_CHOICE
		team["options"] = teams
	var out: Array[Dictionary] = [
		{"key": "vehicle", "label": "Vehicle", "type": TYPE_CHOICE, "value": vehicle, "options": vehicles},
		team,
		{"key": "min_players", "label": "From players (0 any)", "type": TYPE_NUMBER, "value": float(pad["min_players"]), "step": 1.0, "min": 0.0},
		{"key": "max_players", "label": "Up to players (0 no limit)", "type": TYPE_NUMBER, "value": float(pad["max_players"]), "step": 1.0, "min": 0.0},
		{"key": "respawn_sec", "label": "Respawn (s)", "type": TYPE_NUMBER, "value": float(pad["respawn_sec"]), "step": 5.0, "min": 0.0},
		{"key": "abandon_sec", "label": "Return if left (s, 0 never)", "type": TYPE_NUMBER, "value": float(pad["abandon_sec"]), "step": 5.0, "min": 0.0},
		{"key": "enabled", "label": "Enabled", "type": TYPE_BOOL, "value": bool(pad["enabled"])},
	]
	if vehicle == RANDOM:
		var categories: Array[Dictionary] = []
		for c: String in CATEGORIES:
			categories.append({"value": c, "label": CATEGORIES[c]})
		out.insert(1, {"key": "category", "label": "Random from", "type": TYPE_CHOICE,
			"value": str(pad["category"]), "options": categories})
	return out


func set_property(object_id: String, key: String, value: Variant) -> bool:
	var at := _index(object_id)
	if at < 0:
		return false
	var pad := _pads[at].duplicate()
	match key:
		"vehicle":
			if not _vehicles().has(str(value)):
				return false
			pad[key] = str(value)
		"team":
			pad[key] = str(value).strip_edges()
		"respawn_sec", "abandon_sec":
			pad[key] = maxf(float(value), 0.0)
		"enabled":
			pad[key] = bool(value)
		"category":
			if not CATEGORIES.has(str(value)):
				return false
			pad[key] = str(value)
		"min_players", "max_players":
			pad[key] = maxf(roundf(float(value)), 0.0)
			# The range stays one a match can be in: the other end follows.
			if pad["max_players"] > 0.0 and pad["min_players"] > pad["max_players"]:
				pad["max_players" if key == "min_players" else "min_players"] = pad[key]
		_:
			return false
	return _replace(at, pad)


func undo() -> bool:
	return _travel(_undo, _redo)


func redo() -> bool:
	return _travel(_redo, _undo)


func undo_count() -> int:
	return _undo.size()


func redo_count() -> int:
	return _redo.size()


func dirty() -> bool:
	return JSON.stringify(_pads) != _saved


func save() -> String:
	if _doc.is_empty():
		return "this map has no world document"
	var path := _write_path(_doc)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return "could not write %s: %s" % [path, error_string(FileAccess.get_open_error())]
	file.store_string(export_text())
	file.close()
	_saved = JSON.stringify(_pads)
	status.emit("saved %s" % path)
	return ""


func export_text() -> String:
	return JSON.stringify({"format": FORMAT, "version": 1, PADS: _pads}, "\t") + "\n"


func import_text(text: String) -> String:
	var data: Variant = JSON.parse_string(text)
	if not (data is Dictionary and (data as Dictionary).get(PADS) is Array):
		return "not a vehicle pads file"
	var next := _clean(data[PADS])
	if next.size() != (data[PADS] as Array).size():
		return "a pad has no id, vehicle or position, or repeats an id"
	_step()
	_pads = next
	_tell()
	return ""


func _add(pad: Dictionary) -> String:
	var n := 1
	while _index("pad_%d" % n) >= 0:
		n += 1
	pad["id"] = "pad_%d" % n
	_step()
	_pads.append(pad)
	_tell()
	return pad["id"]


func _replace(at: int, pad: Dictionary) -> bool:
	if pad == _pads[at]:
		return false
	_step()
	_pads[at] = pad
	_tell()
	return true


## Keeps the pads as they are, before an edit.
func _step() -> void:
	_undo.append(JSON.stringify(_pads))
	if undo_steps > 0 and _undo.size() > undo_steps:
		_undo.pop_front()
	_redo.clear()


func _travel(from: Array[String], to: Array[String]) -> bool:
	if from.is_empty():
		return false
	to.append(JSON.stringify(_pads))
	_pads = _clean(JSON.parse_string(from.pop_back()))
	_tell()
	return true


func _tell() -> void:
	applied.emit(list())
	changed.emit()


func _index(object_id: String) -> int:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	for i in _pads.size():
		if _pads[i]["id"] == object_id:
			return i
	return -1


func _world_doc() -> String:
	return str(world_doc_fn.call()) if world_doc_fn.is_valid() else ""


## Vehicle id -> label.
func _vehicles() -> Dictionary:
	return _labels if not _labels.is_empty() else _offered()


## The game's vehicles, after "random" when there are any.
func _offered() -> Dictionary:
	var found := _labelled(vehicles_fn)
	if found.is_empty():
		return found
	var out: Dictionary = {RANDOM: "Random vehicle"}
	out.merge(found)
	return out


## " (8+ players)" for a pad with a player range, else "".
static func _range(pad: Dictionary) -> String:
	var low := int(pad["min_players"])
	var high := int(pad["max_players"])
	if high > 0:
		return " (%d-%d players)" % [low, high]
	return " (%d+ players)" % low if low > 0 else ""


## What [param fn] lists, ids or {id, label}, as id -> label.
static func _labelled(fn: Callable) -> Dictionary:
	var out: Dictionary = {}
	if not fn.is_valid():
		return out
	for v: Variant in fn.call():
		if v is Dictionary:
			out[str(v["id"])] = str(v.get("label", v["id"]))
		else:
			out[str(v)] = str(v).capitalize()
	return out


## Where a save goes: beside the world document; an exported game cannot write res://.
static func _write_path(doc: String) -> String:
	var beside := doc.get_basename() + ".pads.json"
	if doc.begins_with("res://") and OS.has_feature("template"):
		return "%s/%s/%s" % [USER_ROOT, doc.get_file().get_basename(), beside.get_file()]
	return beside


## The saved pads: the player's own copy, the file beside the world, else the world's `vehicle_pads`.
static func _read(doc: String) -> Array[Dictionary]:
	if doc.is_empty():
		return []
	for path: String in [_write_path(doc), doc.get_basename() + ".pads.json", doc]:
		if not FileAccess.file_exists(path):
			continue
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if data is Dictionary and (data as Dictionary).get(PADS) is Array:
			return _clean(data[PADS])
	return []


## [param list] as pads with every field, in the form they are written in; bad and repeated ones dropped.
static func _clean(list: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var seen: Dictionary = {}
	for raw: Variant in list:
		if not raw is Dictionary:
			continue
		var pad: Dictionary = (raw as Dictionary).duplicate()
		var at: Variant = pad.get("pos")
		var object_id := _text(pad.get("id"))
		var vehicle := _text(pad.get("vehicle"))
		if object_id.is_empty() or seen.has(object_id) or vehicle.is_empty() or not (at is Array and (at as Array).size() == 3):
			continue
		if not (at as Array).all(func(n: Variant) -> bool: return n is float or n is int):
			continue
		seen[object_id] = true
		pad["id"] = object_id
		pad["vehicle"] = vehicle
		pad["pos"] = [float(at[0]), float(at[1]), float(at[2])]
		pad["yaw"] = _number(pad.get("yaw"), 0.0)
		pad["team"] = _text(pad.get("team"))
		pad["respawn_sec"] = _number(pad.get("respawn_sec"), 30.0)
		pad["abandon_sec"] = _number(pad.get("abandon_sec"), 60.0)
		var on: Variant = pad.get("enabled", true)
		pad["enabled"] = not (on is bool or on is float or on is int) or bool(on)
		pad["min_players"] = maxf(roundf(_number(pad.get("min_players"), 0.0)), 0.0)
		pad["max_players"] = maxf(roundf(_number(pad.get("max_players"), 0.0)), 0.0)
		var category := _text(pad.get("category")).to_lower()
		pad["category"] = category if CATEGORIES.has(category) else ""
		out.append(pad)
	return out


## Text, or a number as a whole one (json reads a team 2 as 2.0); "" for anything else.
static func _text(value: Variant) -> String:
	if value is float or value is int:
		return str(int(value))
	return str(value) if value is String or value is StringName else ""


static func _number(value: Variant, fallback: float) -> float:
	return float(value) if value is float or value is int else fallback


static func _pos(pad: Dictionary) -> Vector3:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	var at: Array = pad["pos"]
	return Vector3(at[0], at[1], at[2])


static func _arr(v: Vector3) -> Array:
	return [snappedf(v.x, 0.001), snappedf(v.y, 0.001), snappedf(v.z, 0.001)]

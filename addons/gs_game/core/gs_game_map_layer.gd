class_name GSGameMapLayer
extends RefCounted

## One map's edit layer: everything an admin added over the base map, as one document. Player spawns, weapon spawns, zones, control points, volumes, entities and placed props, each keyed by an id, plus the world-doc editor's patch for the base map's own items.
##
## Every change is a `put` of one item under one id ([method apply_ops]), so an edit, its undo and its copy on the wire are the same thing. [method add], [method move], [method rotate], [method scale], [method change] and [method remove] each record one undo step; [method begin_group] and [method end_group] make several edits one step. A document may come from a client, a file or a server, so [method load_dict] checks every field; a prop is named by its catalogue id, never by a path. [member max_items] and [member max_bytes] are the server's to set; 0 is unlimited.

const FORMAT := "gs-map-layer"
const VERSION := 1
const PROPS := "props"
const SPAWNS := "spawns"
const WEAPONS := "weapons"
const ZONES := "zones"
const POINTS := "control_points"
const VOLUMES := "volumes"
const ENTITIES := "entities"
## The converted map's own props whose physics was changed, by their index: {index, model, at, phys (an object, or
## false for static), row (what a game needs to spawn it)}.
const MAP_PROPS := "map_props"
const KINDS := [PROPS, SPAWNS, WEAPONS, ZONES, POINTS, VOLUMES, ENTITIES, MAP_PROPS]
const Phys := preload("gs_game_map_phys.gd")
## Kinds stored as the converted world's own items (GameSpice Spawn's GSSpawnWorldDoc shapes) and merged into the world document by [method world_patch].
const WORLD_KINDS := [POINTS, VOLUMES, ENTITIES]
const WORLD_DOC := "res://addons/gs_spawn/edit/gs_spawn_world_doc.gd"
const PATCH_FORMAT := "gs-world-edits"
## Deepest nesting an item may have (a volume's brushes are 4 deep), so a hostile file cannot recurse without end.
const MAX_DEPTH := 8
const SPAWN_FIELDS := {"pos": [], "yaw": 0.0, "team": "", "enabled": true, "weight": 1.0, "tags": []}

## One item changed; [param item] is empty when it was removed.
signal changed(kind: String, id: String, item: Dictionary)
## The whole document was replaced.
signal replaced

var map_id := ""
## Most items a document may hold; 0 is unlimited.
var max_items := 0
## Largest file or wire text accepted, in bytes; 0 is unlimited.
var max_bytes := 0
## Undo steps kept; 0 keeps every one.
var undo_limit := 0

var _items: Dictionary = {}
## The world-doc editor's ops on the base map's own items.
var _world_ops: Array = []
var _undo: Array[Array] = []
var _redo: Array[Array] = []
var _group: Array = []
var _group_depth := 0


func _init(p_map_id: String = "") -> void:
	map_id = p_map_id
	for kind: String in KINDS:
		_items[kind] = {}


func count(kind: String = "") -> int:
	if not kind.is_empty():
		return (_items.get(kind, {}) as Dictionary).size()
	var n := 0
	for k: String in KINDS:
		n += (_items[k] as Dictionary).size()
	return n


func is_empty() -> bool:
	return count() == 0 and _world_ops.is_empty()


func has_item(kind: String, id: String) -> bool:
	return (_items.get(kind, {}) as Dictionary).has(id)


## A copy of an item, or an empty dictionary.
func item(kind: String, id: String) -> Dictionary:
	return ((_items.get(kind, {}) as Dictionary).get(id, {}) as Dictionary).duplicate(true)


## The items of [param kind] ("" is every kind) in id order, as copies with `kind` and `id` added.
func list(kind: String = "") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for k: String in (KINDS if kind.is_empty() else [kind]):
		var ids: Array = (_items.get(k, {}) as Dictionary).keys()
		ids.sort()
		for id: String in ids:
			var it := item(k, id)
			it["kind"] = k
			it["id"] = id
			out.append(it)
	return out


## The live id -> item table of [param kind]; read it, never write it.
func table(kind: String) -> Dictionary:
	return _items.get(kind, {})


func position_of(kind: String, id: String) -> Vector3:
	var it := item(kind, id)
	if kind == MAP_PROPS:
		return vec(it.get("at"))
	return _world_position(kind, it) if WORLD_KINDS.has(kind) else vec(it.get("pos"))


## Places catalogue prop [param prop] and returns the result; its value is the new id. [param rot] is degrees.
func add_prop(prop: String, pos: Vector3, rot := Vector3.ZERO, size := Vector3.ONE, collide := true) -> GSResult:
	return add(PROPS, {"prop": prop, "pos": arr(pos), "rot": arr(rot), "scale": arr(size), "collide": collide})


## Adds [param value] under [param id] (a new one when empty). Value: the id.
func add(kind: String, value: Dictionary, id: String = "") -> GSResult:
	if id.is_empty():
		id = new_id(kind)
	elif has_item(kind, id):
		return GSResult.fail(GSError.CODE_INVALID, "%s '%s' already exists" % [kind, id])
	return _edit(kind, id, value)


## Sets [param fields] on an item; a null value erases that field.
func change(kind: String, id: String, fields: Dictionary) -> GSResult:
	if not has_item(kind, id):
		return _missing(kind, id)
	var next := item(kind, id)
	for f: Variant in fields:
		if fields[f] == null:
			next.erase(f)
		else:
			next[f] = fields[f]
	return _edit(kind, id, next)


# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
func move(kind: String, id: String, pos: Vector3) -> GSResult:
	if not has_item(kind, id):
		return _missing(kind, id)
	if kind == MAP_PROPS:
		return _stays()
	if not WORLD_KINDS.has(kind):
		return change(kind, id, {"pos": arr(pos)})
	var script := _world_script()
	if script == null:
		return GSResult.fail(GSError.CODE_UNSUPPORTED, "moving a %s needs GameSpice Spawn" % kind)
	return change(kind, id, script.call(&"move_fields", kind, item(kind, id), pos))


## Turns an item to [param degrees]; a kind that only faces a way takes the y part. Zones and volumes are boxes and do not turn.
func rotate(kind: String, id: String, degrees: Vector3) -> GSResult:
	if kind == MAP_PROPS:
		return _stays()
	match kind:
		PROPS:
			return change(kind, id, {"rot": arr(degrees)})
		ZONES, VOLUMES:
			return GSResult.fail(GSError.CODE_INVALID, "a %s does not turn" % kind)
	return change(kind, id, {"yaw": wrapf(degrees.y, -180.0, 180.0)})


## A prop's scale, or a zone's size in metres; other kinds have no size.
# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
func scale(kind: String, id: String, size: Vector3) -> GSResult:
	if kind == MAP_PROPS:
		return _stays()
	match kind:
		PROPS:
			return change(kind, id, {"scale": arr(size)})
		ZONES:
			return change(kind, id, {"size": arr(size)})
	return GSResult.fail(GSError.CODE_INVALID, "a %s has no size" % kind)


func remove(kind: String, id: String) -> GSResult:
	return _edit(kind, id, {}) if has_item(kind, id) else _missing(kind, id)


## Copies an item [param offset] metres away. Value: the new id.
func copy_item(kind: String, id: String, offset := Vector3(1.0, 0.0, 0.0)) -> GSResult:
	if not has_item(kind, id):
		return _missing(kind, id)
	begin_group()
	var made := add(kind, item(kind, id))
	var moved := move(kind, str(made.value), position_of(kind, id) + offset) if made.ok else made
	end_group()
	return made if moved.ok else moved


## Edits until the matching [method end_group] are one undo step. Groups nest.
func begin_group() -> void:
	_group_depth += 1


func end_group() -> void:
	_group_depth = maxi(_group_depth - 1, 0)
	if _group_depth == 0 and not _group.is_empty():
		_record(_group)
		_group = []


## How many steps [method undo] can take back.
func undo_count() -> int:
	return _undo.size()


func redo_count() -> int:
	return _redo.size()


func can_undo() -> bool:
	return not _undo.is_empty()


func can_redo() -> bool:
	return not _redo.is_empty()


## Takes the last step back. Value: the ops that did it ([method apply_ops]' shape), empty when there was nothing to undo.
func undo() -> GSResult:
	return _step(_undo, _redo, "before", true)


func redo() -> GSResult:
	return _step(_redo, _undo, "after", false)


## Applies `[{kind, id, item}]` (an empty or missing item removes) without touching the undo history: how the wire's edits land. All of them or, when one is invalid, none.
func apply_ops(ops: Array) -> GSResult:
	var ready: Array[Dictionary] = []
	var grown := count()
	for op: Variant in ops:
		if not (op is Dictionary):
			return _bad("an edit is not an object")
		var d: Dictionary = op
		var kind := str(d.get("kind", ""))
		var id := str(d.get("id", ""))
		var value: Variant = d.get("item")
		if value == null or (value is Dictionary and (value as Dictionary).is_empty()):
			if not KINDS.has(kind):
				return _bad("unknown kind '%s'" % kind)
			ready.append({"kind": kind, "id": id, "item": {}})
			continue
		var checked := check_item(kind, id, value)
		if not checked.ok:
			return checked
		if not has_item(kind, id):
			grown += 1
		ready.append({"kind": kind, "id": id, "item": checked.value})
	if max_items > 0 and grown > max_items and grown > count():
		return GSResult.fail(GSError.CODE_INVALID, "the layer is full (%d items)" % max_items)
	for op in ready:
		_put(op["kind"], op["id"], op["item"])
	return GSResult.success(ready)


## Replaces the ops the world-doc editor (Shift+F9) made on the base map's own items: a `gs-world-edits` patch, or an empty one to clear them.
func set_world_patch(patch: Dictionary) -> GSResult:
	var ops: Variant = patch.get("ops", [])
	if not (ops is Array):
		return _bad("the world patch has no ops list")
	for op: Variant in ops as Array:
		if not (op is Dictionary) or not _plain_value(op, 0):
			return _bad("the world patch holds an op that is not plain data")
	_world_ops = (_normal(ops) as Array)
	replaced.emit()
	return GSResult.success(true)


## The patch that puts this layer's points, volumes and entities, and the base items' edits, into a converted world (GameSpice Spawn's GSSpawnWorldPatch.apply).
func world_patch() -> Dictionary:
	var ops := _world_ops.duplicate(true)
	for kind: String in WORLD_KINDS:
		var ids: Array = (_items[kind] as Dictionary).keys()
		ids.sort()
		for id: String in ids:
			ops.append({"op": "add", "list": kind, "item": item(kind, id)})
	ops.append_array(_map_prop_ops())
	return {"format": PATCH_FORMAT, "version": 1, "map": map_id, "ops": ops}


func to_dict() -> Dictionary:
	var out := {"format": FORMAT, "version": VERSION, "map": map_id}
	for kind: String in KINDS:
		if not (_items[kind] as Dictionary).is_empty():
			out[kind] = (_items[kind] as Dictionary).duplicate(true)
	if not _world_ops.is_empty():
		out["world"] = _world_ops.duplicate(true)
	return out


## The document as text, keys sorted, so equal documents are equal text and hash alike.
func to_text() -> String:
	return JSON.stringify(to_dict(), "\t", true)


## Replaces the document with [param text] and clears the history; on failure nothing changes.
func load_text(text: String) -> GSResult:
	if max_bytes > 0 and text.length() > max_bytes:
		return _bad("the layer is larger than %d bytes" % max_bytes)
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		return _bad("the layer is not a JSON object (line %d)" % json.get_error_line())
	return load_dict(json.data)


func load_dict(doc: Dictionary) -> GSResult:
	if str(doc.get("format", "")) != FORMAT:
		return _bad("not a map layer (format '%s')" % str(doc.get("format", "")))
	if int(float(str(doc.get("version", 0)))) > VERSION:
		return _bad("the layer was made by a newer version")
	var next := {}
	var total := 0
	for kind: String in KINDS:
		var items: Variant = doc.get(kind, {})
		if not (items is Dictionary):
			return _bad("%s is not an object" % kind)
		var clean := {}
		for id: Variant in items as Dictionary:
			var checked := check_item(kind, str(id), (items as Dictionary)[id])
			if not checked.ok:
				return checked
			clean[str(id)] = checked.value
		next[kind] = clean
		total += clean.size()
	if max_items > 0 and total > max_items:
		return _bad("the layer holds %d items, more than %d" % [total, max_items])
	var ops: Variant = doc.get("world", [])
	if not (ops is Array) or not _plain_value(ops, 0):
		return _bad("the world edits are not a plain list")
	for op: Variant in ops as Array:
		if not (op is Dictionary):
			return _bad("a world edit is not an object")
	_items = next
	_world_ops = _normal(ops)
	_forget_history()
	replaced.emit()
	return GSResult.success(total)


func clear() -> void:
	for kind: String in KINDS:
		_items[kind] = {}
	_world_ops = []
	_forget_history()
	replaced.emit()


## An id for a new item, unique across editors without asking the server.
static func new_id(kind: String) -> String:
	return "%s_%08x" % [kind.left(kind.length() - 1), randi()]


static func is_safe_id(id: String) -> bool:
	if id.is_empty() or id.length() > 96:
		return false
	for c in id.to_utf8_buffer():
		var letter := (c >= 97 and c <= 122) or (c >= 65 and c <= 90) or (c >= 48 and c <= 57)
		if not letter and not (c in [45, 46, 47, 95]):  # - . / _
			return false
	return not id.contains("..") and not id.begins_with("/")


# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
## [param value] as a stored item of [param kind]: numbers as floats, defaults filled in. Fails with the field at fault.
static func check_item(kind: String, id: String, value: Variant) -> GSResult:
	if not KINDS.has(kind):
		return _bad("unknown kind '%s'" % kind)
	if not is_safe_id(id):
		return _bad("bad id '%s'" % id.left(96))
	if not (value is Dictionary) or not _plain_value(value, 0):
		return _bad("%s '%s' is not plain data" % [kind, id])
	var it: Dictionary = _normal(value)
	it.erase("kind")
	it.erase("id")
	if kind == MAP_PROPS:
		return _check_map_prop(id, it)
	if WORLD_KINDS.has(kind) or (kind == SPAWNS and it.get("removed") == true):
		return GSResult.success(it)  # {removed: true} under a map point's id takes that point out
	for f: String in {PROPS: ["pos", "rot", "scale"], ZONES: ["pos", "size"]}.get(kind, ["pos"]):
		if not it.has(f) and f != "pos":
			it[f] = {"rot": [0.0, 0.0, 0.0], "scale": [1.0, 1.0, 1.0], "size": [4.0, 3.0, 4.0]}[f]
		if not _is_vec(it.get(f)):
			return _bad("%s '%s' has no valid %s" % [kind, id, f])
	match kind:
		PROPS:
			if not is_safe_id(str(it.get("prop", ""))):
				return _bad("prop '%s' names no catalogue prop" % id)
			for n: float in it["scale"]:
				if absf(n) < 0.001:
					return _bad("prop '%s' has a zero scale" % id)
			it["collide"] = _flag(it.get("collide"), true)
			if it.has("phys") and it["phys"] == null:
				it.erase("phys")
			if it.has("phys") and Phys.why_bad(it["phys"]) != "":
				return _bad("prop '%s' physics %s" % [id, Phys.why_bad(it["phys"])])
		SPAWNS:
			for f: String in SPAWN_FIELDS:
				if not it.has(f):
					it[f] = (SPAWN_FIELDS[f] as Array).duplicate() if SPAWN_FIELDS[f] is Array else SPAWN_FIELDS[f]
		WEAPONS:
			if str(it.get("weapon", "")).is_empty():
				return _bad("weapon spawn '%s' names no weapon" % id)
		ZONES:
			if str(it.get("zone", "")).is_empty():
				return _bad("zone '%s' has no type" % id)
	if kind != PROPS:
		it["enabled"] = _flag(it.get("enabled"), true)
		if it.has("yaw") and not (it["yaw"] is float):
			return _bad("%s '%s' has no valid yaw" % [kind, id])
	return GSResult.success(it)


static func vec(v: Variant) -> Vector3:
	return Vector3(float(v[0]), float(v[1]), float(v[2])) if _is_vec(v) else Vector3.ZERO


static func arr(p: Vector3) -> Array:
	return [snappedf(p.x, 0.0001), snappedf(p.y, 0.0001), snappedf(p.z, 0.0001)]


static func _is_vec(v: Variant) -> bool:
	if not (v is Array) or (v as Array).size() != 3:
		return false
	for n: Variant in v as Array:
		if not (n is float or n is int) or absf(float(n)) > 1000000.0:
			return false
	return true


static func _flag(v: Variant, fallback: bool) -> bool:
	return v if v is bool else fallback


## Whether [param v] is JSON data with finite numbers and sane nesting.
static func _plain_value(v: Variant, depth: int) -> bool:
	if depth > MAX_DEPTH:
		return false
	match typeof(v):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return true
		TYPE_FLOAT:
			return is_finite(v)
		TYPE_ARRAY:
			for e: Variant in v as Array:
				if not _plain_value(e, depth + 1):
					return false
			return true
		TYPE_DICTIONARY:
			for k: Variant in v as Dictionary:
				if not (k is String) or not _plain_value((v as Dictionary)[k], depth + 1):
					return false
			return true
	return false


## A deep copy with every number a float, as JSON reads them back, so an item hashes the same before and after a trip.
static func _normal(v: Variant) -> Variant:
	if v is int:
		return float(v)
	if v is Array:
		var list_out: Array = []
		for e: Variant in v as Array:
			list_out.append(_normal(e))
		return list_out
	if v is Dictionary:
		var out := {}
		for k: Variant in v as Dictionary:
			out[k] = _normal((v as Dictionary)[k])
		return out
	return v


static func _bad(why: String) -> GSResult:
	return GSResult.fail(GSError.CODE_INVALID, why)


static func _missing(kind: String, id: String) -> GSResult:
	return GSResult.fail(GSError.CODE_STATE, "no %s '%s'" % [kind, id])


func _edit(kind: String, id: String, value: Dictionary) -> GSResult:
	var before := item(kind, id)
	var done := apply_ops([{"kind": kind, "id": id, "item": value}])
	if not done.ok:
		return done
	var after := item(kind, id)
	if before != after:
		_group.append({"kind": kind, "id": id, "before": before, "after": after})
		if _group_depth == 0:
			_record(_group)
			_group = []
	return GSResult.success(id)


func _record(steps: Array) -> void:
	_undo.append(steps)
	_redo.clear()
	while undo_limit > 0 and _undo.size() > undo_limit:
		_undo.pop_front()


func _step(from: Array[Array], to: Array[Array], side: String, backwards: bool) -> GSResult:
	if from.is_empty():
		return GSResult.success([])
	var steps: Array = from.back()
	var ops: Array = []
	for s: Dictionary in steps:
		ops.append({"kind": s["kind"], "id": s["id"], "item": s[side]})
	if backwards:
		ops.reverse()
	var done := apply_ops(ops)
	if done.ok:
		to.append(from.pop_back())
	return done


func _put(kind: String, id: String, value: Dictionary) -> void:
	var items: Dictionary = _items[kind]
	if value.is_empty():
		if not items.erase(id):
			return
	else:
		items[id] = value.duplicate(true)
	changed.emit(kind, id, value)


func _forget_history() -> void:
	_undo.clear()
	_redo.clear()
	_group = []
	_group_depth = 0


static func _world_script() -> GDScript:
	return load(WORLD_DOC) as GDScript if ResourceLoader.exists(WORLD_DOC) else null


static func _world_position(kind: String, it: Dictionary) -> Vector3:
	var script := _world_script()
	return script.call(&"position_of", kind, it) if script != null else Vector3.ZERO


# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
static func _stays() -> GSResult:
	return GSResult.fail(GSError.CODE_INVALID, "a map's own prop stays where the map has it")


# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
static func _check_map_prop(id: String, it: Dictionary) -> GSResult:
	var index: Variant = it.get("index")
	if not (index is float or index is int) or not is_finite(float(index)) or float(index) < 0.0:
		return _bad("map prop '%s' has no index" % id)
	if str(it.get("model", "")) == "" or not _is_vec(it.get("at")):
		return _bad("map prop '%s' needs the map's model and place" % id)
	var phys: Variant = it.get("phys")
	if not (phys is bool and not phys) and Phys.why_bad(phys) != "":
		return _bad("map prop '%s' physics %s" % [id, Phys.why_bad(phys)])
	if it.has("row") and not it["row"] is Dictionary:
		return _bad("map prop '%s' has a row that is not an object" % id)
	return GSResult.success(it)


## The converter keeps these over a regen of the map: it writes the prop's phys_edit from them.
func _map_prop_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var edits := table(MAP_PROPS)
	var ids := edits.keys()
	ids.sort()
	for id: String in ids:
		var it: Dictionary = edits[id]
		var op := {"op": "set", "list": "props", "index": int(it["index"]), "match": {"model": it["model"], "at": it["at"]}}
		if it["phys"] is Dictionary:
			op["set"] = {"phys": it["phys"]}
		else:
			op["unset"] = ["phys"]
		out.append(op)
	return out

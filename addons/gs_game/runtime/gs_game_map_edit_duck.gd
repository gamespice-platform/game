extends "gs_game_map_edit_provider.gd"

## A provider that does not extend the base script (an addon that must load without gs-game), made into one:
## every method it has is forwarded, every one it lacks keeps the base default, and its signals are passed on.

## The object the calls go to.
var of: RefCounted = null


## Whether [param object] is enough of a provider: it names itself and lists its objects.
static func fits(object: Object) -> bool:
	return object != null and object.has_method(&"id") and object.has_method(&"rows")


func _init(p_of: RefCounted) -> void:
	of = p_of
	if of.has_signal(&"changed"):
		of.connect(&"changed", changed.emit)
	if of.has_signal(&"status"):
		of.connect(&"status", status.emit)
	if of.has_signal(&"selection_wanted"):
		of.connect(&"selection_wanted", selection_wanted.emit)


func _ask(method: StringName, args: Array, fallback: Variant) -> Variant:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	return of.callv(method, args) if of.has_method(method) else fallback


func _dictionaries(method: StringName, args: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	out.assign(_ask(method, args, []) as Array)
	return out


func id() -> String:
	return str(_ask(&"id", [], ""))


func title() -> String:
	return str(_ask(&"title", [], super()))


func refuse_reason() -> String:
	return str(_ask(&"refuse_reason", [], ""))


func attach(with: Dictionary) -> void:
	context = with
	_ask(&"attach", [with], null)


func detach() -> void:
	_ask(&"detach", [], null)
	context = {}


func set_shown(on: bool) -> void:
	_ask(&"set_shown", [on], null)


func replaces() -> PackedStringArray:
	return PackedStringArray(_ask(&"replaces", [], PackedStringArray()))


func draws_area(kind: String) -> bool:
	return bool(_ask(&"draws_area", [kind], false))


func area_height(kind: String) -> float:
	return float(_ask(&"area_height", [kind], 3.0))


func kinds() -> Array[Dictionary]:
	return _dictionaries(&"kinds", [])


func rows() -> Array[Dictionary]:
	return _dictionaries(&"rows", [])


func placement(object_id: String) -> Dictionary:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	return _ask(&"placement", [object_id], {})


func place(object_id: String, to: Dictionary) -> bool:
	return bool(_ask(&"place", [object_id, to], false))


func outline(object_id: String) -> AABB:  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	return of.call(&"outline", object_id) if of.has_method(&"outline") else super(object_id)


func create(kind: String, pos: Vector3, facing: Vector3) -> String:
	return str(_ask(&"create", [kind, pos, facing], ""))


func duplicate_object(object_id: String, pos: Vector3) -> String:
	return str(_ask(&"duplicate_object", [object_id, pos], ""))


func remove(object_id: String) -> bool:
	return bool(_ask(&"remove", [object_id], false))


func properties(object_id: String) -> Array[Dictionary]:
	return _dictionaries(&"properties", [object_id])


func set_property(object_id: String, key: String, value: Variant) -> bool:
	return bool(_ask(&"set_property", [object_id, key, value], false))


func selection_changed(ids: PackedStringArray) -> void:
	_ask(&"selection_changed", [ids], null)


func handle_key(key: InputEventKey) -> bool:
	return bool(_ask(&"handle_key", [key], false))


func key_hints() -> Array[PackedStringArray]:
	var out: Array[PackedStringArray] = []
	out.assign(_ask(&"key_hints", [], []) as Array)
	return out


func undo() -> bool:
	return bool(_ask(&"undo", [], false))


func redo() -> bool:
	return bool(_ask(&"redo", [], false))


func undo_count() -> int:
	return int(_ask(&"undo_count", [], 0))


func redo_count() -> int:
	return int(_ask(&"redo_count", [], 0))


func dirty() -> bool:
	return bool(_ask(&"dirty", [], false))


func save() -> String:
	return str(_ask(&"save", [], ""))


func revert() -> String:
	return str(of.call(&"revert")) if of.has_method(&"revert") else super()


func export_text() -> String:
	return str(_ask(&"export_text", [], ""))


func import_text(text: String) -> String:
	return str(_ask(&"import_text", [text], super(text)))

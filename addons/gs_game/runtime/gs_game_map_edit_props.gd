extends "res://addons/gs_game/runtime/gs_game_map_edit_provider.gd"

## The map editor's Props tab, over the running map's edit layer ([GSGameMapLayers]): the mode registers it by itself. It edits the layer and nothing else, so the layer node saves and syncs: the server and a solo game write directly, an admin's client edits its copy and the server checks each edit again. A prop's size is its scaled mesh box, so the size rows and handles work in metres. No class_name.

const Thumbs := preload("gs_game_map_edit_thumbs.gd")
const Phys := preload("../core/gs_game_map_phys.gd")
const PROPS := "props"
const NO_BOX := AABB(Vector3(-0.5, 0.0, -0.5), Vector3.ONE)
const TURN_STEP := 15.0
const MIN_SCALE := 0.01

## func() -> bool: whether this player may edit the map now.
var may_fn: Callable = Callable()
## func() -> String: the running map's id.
var map_fn: Callable = Callable()

var layers: GSGameMapLayers = null
## Prop id -> its mesh box at scale one.
var _boxes: Dictionary[String, AABB] = {}
var _thumbs: Thumbs = null
var _opened := 0
var _told := false


func _init(may: Callable = Callable(), map: Callable = Callable()) -> void:
	may_fn = may
	map_fn = map


func id() -> String:
	return PROPS


func title() -> String:
	return "Props"


func refuse_reason() -> String:
	if may_fn.is_valid() and not bool(may_fn.call()):
		return "Placing props needs the map editing permission."
	var map_id := str(map_fn.call()) if map_fn.is_valid() else str(context.get("map_id", ""))
	if GSGameMapLayers.current(map_id) == null:
		return "This map has no edit layer."
	return ""


func attach(with: Dictionary) -> void:
	context = with
	layers = GSGameMapLayers.current(str(with.get("map_id", "")))
	if layers == null:
		return
	_opened = layers.layer.undo_count()
	layers.layer.changed.connect(_on_item_changed)
	layers.layer.replaced.connect(_tell)
	layers.refused.connect(_on_refused)
	layers.saved.connect(_on_saved)


func detach() -> void:
	if is_instance_valid(layers):
		layers.layer.changed.disconnect(_on_item_changed)
		layers.layer.replaced.disconnect(_tell)
		layers.refused.disconnect(_on_refused)
		layers.saved.disconnect(_on_saved)
	layers = null
	if is_instance_valid(_thumbs):
		_thumbs.queue_free()
	_thumbs = null
	context = {}


func set_shown(on: bool) -> void:
	if is_instance_valid(_thumbs):
		_thumbs.set_running(on)


func kinds() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not is_instance_valid(layers):
		return out
	if not is_instance_valid(_thumbs):
		_thumbs = Thumbs.new()
		_thumbs.catalogue = layers.catalogue
		(Engine.get_main_loop() as SceneTree).root.add_child.call_deferred(_thumbs)
	for e: Dictionary in layers.catalogue.search():
		var prop := str(e["id"])
		out.append({"id": prop, "label": str(e["name"]), "hint": "%s (%s)" % [prop, e["category"]], "icon": _thumbs.icon(prop)})
	return out


func rows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not is_instance_valid(layers):
		return out
	var table := layers.layer.table(PROPS)
	for object_id: String in table:
		var item: Dictionary = table[object_id]
		var prop := str(item["prop"])
		var e := layers.catalogue.entry(prop)
		out.append({"id": object_id, "name": str(e.get("name", prop)), "kind": str(e.get("category", "missing")), "team": "",
			"pos": GSGameMapLayer.vec(item["pos"]), "disabled": e.is_empty()})
	return out


func placement(object_id: String) -> Dictionary:
	var item := _item(object_id)
	if item.is_empty():
		return {}
	return {"pos": GSGameMapLayer.vec(item["pos"]), "yaw": GSGameMapLayer.vec(item["rot"]).y,
		"size": (_box(str(item["prop"])).size * GSGameMapLayer.vec(item["scale"])).abs(), "turns": true, "resizes": true}


func outline(object_id: String) -> AABB:
	var item := _item(object_id)
	if item.is_empty():
		return NO_BOX
	var box := _box(str(item["prop"]))
	var scale := GSGameMapLayer.vec(item["scale"]).abs()
	return AABB(box.position * scale, box.size * scale)


func place(object_id: String, to: Dictionary) -> bool:
	var item := _item(object_id)
	if item.is_empty():
		return false
	var fields: Dictionary = {}
	if to.has("pos"):
		fields["pos"] = GSGameMapLayer.arr(to["pos"])
	if to.has("yaw"):
		var rot := GSGameMapLayer.vec(item["rot"])
		rot.y = float(to["yaw"])
		fields["rot"] = GSGameMapLayer.arr(rot)
	if to.has("size"):
		var base := _box(str(item["prop"])).size
		var want: Vector3 = to["size"]
		var scale := GSGameMapLayer.vec(item["scale"])
		for axis in 3:
			if base[axis] > 0.001:
				scale[axis] = maxf(want[axis] / base[axis], MIN_SCALE)
		fields["scale"] = GSGameMapLayer.arr(scale)
	return _change(object_id, fields)


func create(kind: String, pos: Vector3, facing: Vector3) -> String:
	if not is_instance_valid(layers) or not layers.catalogue.has(kind):
		return ""
	var yaw := 0.0
	if Vector2(facing.x, facing.z).length_squared() > 0.0001:
		yaw = snappedf(rad_to_deg(atan2(-facing.x, -facing.z)), TURN_STEP)
	var made := layers.layer.add_prop(kind, pos, Vector3(0.0, yaw, 0.0))
	return str(made.value) if _said(made) else ""


func duplicate_object(object_id: String, pos: Vector3) -> String:
	var item := _item(object_id)
	if item.is_empty():
		return ""
	var copy := item.duplicate(true)
	copy["pos"] = GSGameMapLayer.arr(pos)
	var made := layers.layer.add(GSGameMapLayer.PROPS, copy)
	return str(made.value) if _said(made) else ""


func remove(object_id: String) -> bool:
	return is_instance_valid(layers) and _said(layers.layer.remove(PROPS, object_id))


func properties(object_id: String) -> Array[Dictionary]:
	var item := _item(object_id)
	if item.is_empty():
		return []
	var options: Array[Dictionary] = []
	for e: Dictionary in layers.catalogue.search():
		options.append({"value": str(e["id"]), "label": str(e["name"])})
	var rot := GSGameMapLayer.vec(item["rot"])
	var out: Array[Dictionary] = [
		{"key": "prop", "label": "Prop", "type": TYPE_CHOICE, "value": str(item["prop"]), "options": options},
		{"key": "scale", "label": "Scale", "type": TYPE_NUMBER, "value": GSGameMapLayer.vec(item["scale"]).x, "step": 0.1, "min": MIN_SCALE},
		{"key": "pitch", "label": "Pitch (deg)", "type": TYPE_NUMBER, "value": rot.x, "step": TURN_STEP},
		{"key": "roll", "label": "Roll (deg)", "type": TYPE_NUMBER, "value": rot.z, "step": TURN_STEP},
		{"key": "collide", "label": "Solid", "type": TYPE_BOOL, "value": bool(item["collide"])},
	]
	out.append_array(Phys.property_rows(item.get("phys"), true))
	return out


func set_property(object_id: String, key: String, value: Variant) -> bool:
	var item := _item(object_id)
	if item.is_empty():
		return false
	var rot := GSGameMapLayer.vec(item["rot"])
	match key:
		"prop":
			return layers.catalogue.has(str(value)) and _change(object_id, {"prop": str(value)})
		"scale":
			var s := maxf(float(value), MIN_SCALE)
			return _change(object_id, {"scale": GSGameMapLayer.arr(Vector3(s, s, s))})
		"pitch":
			rot.x = float(value)
		"roll":
			rot.z = float(value)
		"collide":
			return _change(object_id, {"collide": bool(value)})
		_:
			if Phys.has_key(key):
				return _change(object_id, {"phys": Phys.edited(item.get("phys"), key, value)})
			return false
	return _change(object_id, {"rot": GSGameMapLayer.arr(rot)})


func undo() -> bool:
	return is_instance_valid(layers) and _said(layers.layer.undo())


func redo() -> bool:
	return is_instance_valid(layers) and _said(layers.layer.redo())


func undo_count() -> int:
	return layers.layer.undo_count() if is_instance_valid(layers) else 0


func redo_count() -> int:
	return layers.layer.redo_count() if is_instance_valid(layers) else 0


## The layer node writes the file by itself unless autosave is off.
func dirty() -> bool:
	return is_instance_valid(layers) and layers.save_delay < 0.0 and layers.is_dirty()


func save() -> String:
	return _why(layers.save()) if is_instance_valid(layers) else "there is no edit layer"


## Undoes what was edited since the editor opened; the layer's history also holds its other objects (zones).
func revert() -> String:
	while undo_count() > _opened:
		if not undo():
			return "could not undo every edit"
	return ""


## The whole layer, the file a server loads.
func export_text() -> String:
	return layers.layer.to_text() if is_instance_valid(layers) else ""


func import_text(text: String) -> String:
	return _why(layers.layer.load_text(text)) if is_instance_valid(layers) else "there is no edit layer"


func _item(object_id: String) -> Dictionary:
	if not is_instance_valid(layers) or not layers.layer.has_item(PROPS, object_id):
		return {}
	return layers.layer.item(PROPS, object_id)


func _change(object_id: String, fields: Dictionary) -> bool:
	return not fields.is_empty() and _said(layers.layer.change(PROPS, object_id, fields))


func _why(res: GSResult) -> String:
	return "" if res.ok else res.error.message


func _said(res: GSResult) -> bool:
	if not res.ok:
		status.emit(res.error.message)
	return res.ok


func _box(prop: String) -> AABB:
	if _boxes.has(prop):
		return _boxes[prop]
	var node := layers.catalogue.instance(prop)
	var box := NO_BOX
	if node != null:
		var found := Thumbs.bounds(node, node.transform)
		if found.has_surface():
			box = found
		node.free()
	_boxes[prop] = box
	return box


func _on_item_changed(_kind: String, _id: String, _item_now: Dictionary) -> void:
	_tell()


## Many items can change at once (an import, the server's copy): the editor reads the rows once.
func _tell() -> void:
	if not _told:
		_told = true
		_emit_changed.call_deferred()


func _emit_changed() -> void:
	_told = false
	changed.emit()


func _on_refused(why: String) -> void:
	status.emit(why)


func _on_saved(_map_id: String) -> void:
	status.emit("saved")

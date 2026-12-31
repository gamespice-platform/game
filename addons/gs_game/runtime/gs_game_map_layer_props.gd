class_name GSGameMapLayerProps
extends GSSimGameMapProps

## Draws and collides the props of a [GSGameMapLayer], following its edits. A layer of more than [member at_once] props is built a cell at a time, [member frame_ms] of each frame, so opening it does not stall one frame; its later cells are not solid until built ([method flush] finishes at once).
##
## Props are grouped in cells of [member cell] metres: one drawn group (merged by GameSpice Map's GSMapPropBatch when installed) and one static body with a shape per prop. A changed prop swaps its own shape and redraws only its cells, once a frame however many edits arrived.

const CHANNEL := "game.map_layer"
const BATCHER := "res://addons/gs_map/bsp/gs_map_prop_batch.gd"

## The props of a cell are on screen again after an edit.
signal rebuilt(cells: int)

## The edge of a cell, metres; set before [method bind].
var cell := 64.0
## Build meshes; a dedicated server has no use for them.
var visuals := true
## Build static bodies.
var collisions := true
## Collide with every triangle of a prop instead of a convex hull per mesh; call [method rebuild] after changing it. A ladder's gaps are then open, and a server tick near many props costs far more.
var exact := false:
	set(on):
		exact = on
		_shapes.clear()
		_meshes.clear()
## How far, in metres, a prop's collision hull may sit inside its mesh's hull so that it has fewer corners, which is what the physics tick pays for; 0 keeps every corner. Call [method rebuild] after changing it.
var hull_tolerance := 0.03:
	set(metres):
		hull_tolerance = metres
		_shapes.clear()
var collision_layer := 1
## Milliseconds of a frame spent building a whole layer; 0 builds it all at once.
var frame_ms := 8.0
## A layer of no more props than this is built at once.
var at_once := 64
var catalogue: GSGamePropCatalogue = null

var _layer: GSGameMapLayer = null
## cell -> {ids: {id: true}, owners: {shape owner: id}, view: Node3D, body: StaticBody3D}
var _cells: Dictionary = {}
var _cell_of: Dictionary = {}
## id -> shape owner in its cell's body.
var _owners: Dictionary = {}
var _dirty: Dictionary = {}
var _queued := false
## The whole-layer build: ids in cell order, how far it is, the ones still to place, and the cells drawn.
var _order := PackedStringArray()
var _next := 0
var _waiting: Dictionary = {}
var _built := 0
## prop -> {scale: Array[Shape3D]}
var _shapes: Dictionary = {}
## prop -> Array[PackedVector3Array], the points of each mesh.
var _meshes: Dictionary = {}
var _missing: Dictionary = {}
## id -> the field (GameSpice Props) whose body carries this prop: neither drawn nor solid here meanwhile.
var _carried: Dictionary = {}
## GameSpice Map's merger, or null when that addon is not installed; looked up once, not per cell.
var _batcher: GDScript = load(BATCHER) as GDScript if ResourceLoader.exists(BATCHER) else null


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS  # a paused solo game still finishes the layer it was given


func _ready() -> void:
	set_process(building())


## Follows [param layer], building everything it holds now.
func bind(layer: GSGameMapLayer, props: GSGamePropCatalogue) -> void:
	unbind()
	catalogue = props
	_layer = layer
	layer.changed.connect(_on_changed)
	layer.replaced.connect(rebuild)
	rebuild()


func unbind() -> void:
	if _layer != null:
		_layer.changed.disconnect(_on_changed)
		_layer.replaced.disconnect(rebuild)
	_layer = null
	_clear()


## Builds every cell again: at once for a small layer, else over the coming frames.
func rebuild() -> void:
	_clear()
	if _layer == null:
		return
	var items := _layer.table(GSGameMapLayer.PROPS)
	var cells: Dictionary = {}
	for id: String in items:
		var key := _key_of(items[id])
		if not cells.has(key):
			cells[key] = []
		(cells[key] as Array).append(id)
		_waiting[id] = true
	for key: Vector3i in cells:
		for id: String in cells[key]:
			_order.append(id)
	if items.size() <= at_once or frame_ms <= 0.0 or not is_inside_tree():
		flush()
	else:
		set_process(true)


## True while a whole layer is still being built.
func building() -> bool:
	return not _waiting.is_empty()


## Finishes building and draws the changed cells now.
func flush() -> void:
	var _done := build_step(0.0)
	_draw_dirty()


func cell_count() -> int:
	return _cells.size()


## The prop id of [param shape] (a ray hit's `shape`) on [param body], or "" when it is not one of these.
func prop_at(body: Object, shape: int) -> String:
	var moving := body as RigidBody3D
	if moving != null:
		return str(moving.get_meta(&"layer_prop", ""))
	var hit := body as StaticBody3D
	if hit == null or shape < 0 or not is_ancestor_of(hit):
		return ""
	var c: Dictionary = _cells.get(hit.get_meta(&"cell", Vector3i.ZERO), {})
	return str((c.get("owners", {}) as Dictionary).get(hit.shape_find_owner(shape), ""))


## The transform an item is drawn at.
static func transform_of(item: Dictionary) -> Transform3D:
	var turn := GSGameMapLayer.vec(item.get("rot")) * (PI / 180.0)
	return Transform3D(Basis.from_euler(turn) * Basis.from_scale(GSGameMapLayer.vec(item.get("scale"))), GSGameMapLayer.vec(item.get("pos")))


func _on_changed(kind: String, id: String, item: Dictionary) -> void:
	if kind != GSGameMapLayer.PROPS:
		return
	var _was := _waiting.erase(id)
	_take_out(id)
	if not item.is_empty():
		_place(id, item)
	_draw_soon()


## Hands placed props to the bodies of [param field] (GameSpice Props' GSPropPhysField), built from
## [param rows]: each is drawn on its body and no longer solid here, until the field leaves the tree.
func carry(field: Node, rows: Array) -> void:
	if _layer == null or field == null:
		return
	var items := _layer.table(GSGameMapLayer.PROPS)
	for n in rows.size():
		var id := str((rows[n] as Dictionary).get("layer", ""))
		if id.is_empty() or not items.has(id):
			continue
		var body := field.call(&"body_of", n) as RigidBody3D
		if body == null:
			continue
		_carried[id] = field
		body.set_meta(&"layer_prop", id)
		_place_again(id, items[id])
		var made := catalogue.instance(str(items[id]["prop"])) if visuals and catalogue != null else null
		if made != null:
			made.transform = body.global_transform.affine_inverse() * transform_of(items[id]) * made.transform
			body.add_child(made)
	var _on := field.tree_exiting.connect(_put_back.bind(field), CONNECT_ONE_SHOT)


## The field is gone: what it carried is a fixed prop again.
func _put_back(field: Node) -> void:
	for id: String in _carried.keys():
		if _carried[id] != field:
			continue
		var _was := _carried.erase(id)
		if _layer != null and is_inside_tree() and _layer.table(GSGameMapLayer.PROPS).has(id):
			_place_again(id, _layer.table(GSGameMapLayer.PROPS)[id])


func _place_again(id: String, item: Dictionary) -> void:
	if _cell_of.has(id):
		_take_out(id)
		_place(id, item)
		_draw_soon()


func _draw_soon() -> void:
	if not _queued:
		_queued = true
		_draw_dirty.call_deferred()


## The box round a prop's model, unscaled; empty when it has no model. Works without a screen.
func box_of(prop: String) -> AABB:
	var box := AABB()
	var first := true
	for points in _meshes_of(prop):
		for p in points:
			box = AABB(p, Vector3.ZERO) if first else box.expand(p)
			first = false
	return box


func _take_out(id: String) -> void:
	if not _cell_of.has(id):
		return
	var key: Vector3i = _cell_of[id]
	var c: Dictionary = _cells[key]
	(c["ids"] as Dictionary).erase(id)
	_cell_of.erase(id)
	_dirty[key] = true
	if _owners.has(id):
		(c["body"] as StaticBody3D).remove_shape_owner(_owners[id])
		(c["owners"] as Dictionary).erase(_owners[id])
		_owners.erase(id)


func _say_missing(prop: String) -> void:
	if not _missing.has(prop):
		_missing[prop] = true
		GSLog.warn(CHANNEL, "a placed prop is not installed here", {"prop": prop})


func _clear() -> void:
	for key: Vector3i in _cells:
		for part: String in ["view", "body"]:
			if _cells[key][part] != null:
				(_cells[key][part] as Node).free()
	_cells.clear()
	_cell_of.clear()
	_owners.clear()
	_dirty.clear()
	_order.clear()
	_waiting.clear()
	_next = 0
	_built = 0
	set_process(false)

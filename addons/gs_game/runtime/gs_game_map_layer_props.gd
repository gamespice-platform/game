class_name GSGameMapLayerProps
extends Node3D

## Draws and collides the props of a [GSGameMapLayer], following its edits.
##
## Props are grouped in cells of [member cell] metres. A cell is one drawn group (merged by GameSpice Map's GSMapPropBatch when it is installed) and one static body with a shape per prop. A changed prop swaps its own shape and redraws only its cells, once a frame however many edits arrived.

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
var collision_layer := 1
var catalogue: GSGamePropCatalogue = null

var _layer: GSGameMapLayer = null
## cell -> {ids: {id: true}, owners: {shape owner: id}, view: Node3D, body: StaticBody3D}
var _cells: Dictionary = {}
var _cell_of: Dictionary = {}
## id -> shape owner in its cell's body.
var _owners: Dictionary = {}
var _dirty: Dictionary = {}
var _queued := false
## "prop|scale" -> Array[Shape3D]
var _shapes: Dictionary = {}
## prop -> Array[PackedVector3Array], the points of each mesh.
var _meshes: Dictionary = {}
var _missing: Dictionary = {}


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


## Builds every cell again, now.
func rebuild() -> void:
	_clear()
	if _layer == null:
		return
	var items := _layer.table(GSGameMapLayer.PROPS)
	for id: String in items:
		_place(id, items[id])
	flush()


## Draws the changed cells now instead of at the end of the frame.
func flush() -> void:
	_queued = false
	var n := _dirty.size()
	for key: Vector3i in _dirty:
		_draw_cell(key)
	_dirty.clear()
	if n > 0:
		rebuilt.emit(n)


func cell_count() -> int:
	return _cells.size()


## The prop id of [param shape] (a ray hit's `shape`) on [param body], or "" when it is not one of these.
func prop_at(body: Object, shape: int) -> String:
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
	_take_out(id)
	if not item.is_empty():
		_place(id, item)
	if not _queued:
		_queued = true
		flush.call_deferred()


func _place(id: String, item: Dictionary) -> void:
	var key := Vector3i((GSGameMapLayer.vec(item["pos"]) / cell).floor())
	if not _cells.has(key):
		_cells[key] = {"ids": {}, "owners": {}, "view": null, "body": null}
	_cells[key]["ids"][id] = true
	_cell_of[id] = key
	_dirty[key] = true
	if collisions and bool(item.get("collide", true)):
		_collide(key, id, item)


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


func _collide(key: Vector3i, id: String, item: Dictionary) -> void:
	var shapes := _shapes_of(str(item["prop"]), GSGameMapLayer.vec(item["scale"]))
	if shapes.is_empty():
		return
	var body: StaticBody3D = _cells[key]["body"]
	if body == null:
		body = StaticBody3D.new()
		body.name = "Body_%d_%d_%d" % [key.x, key.y, key.z]
		body.set_meta(&"cell", key)
		body.collision_layer = collision_layer
		body.collision_mask = 0
		_cells[key]["body"] = body
	var owner_id := body.create_shape_owner(self)
	# The size is in the shape, so the body's transform is a pure turn.
	body.shape_owner_set_transform(owner_id, Transform3D(Basis.from_euler(GSGameMapLayer.vec(item["rot"]) * (PI / 180.0)), GSGameMapLayer.vec(item["pos"])))
	for shape: Shape3D in shapes:
		body.shape_owner_add_shape(owner_id, shape)
	_cells[key]["owners"][owner_id] = id
	_owners[id] = owner_id


func _draw_cell(key: Vector3i) -> void:
	var c: Dictionary = _cells[key]
	var old: Node3D = c["view"]
	if old != null:
		old.free()
		c["view"] = null
	var ids: Dictionary = c["ids"]
	if ids.is_empty():
		if c["body"] != null:
			(c["body"] as Node).free()
		_cells.erase(key)
		return
	if c["body"] != null and not (c["body"] as Node).is_inside_tree():
		add_child(c["body"])  # filled first: a body in the space re-registers on every shape
	if not visuals:
		return
	var view := Node3D.new()
	view.name = "Props_%d_%d_%d" % [key.x, key.y, key.z]
	var items := _layer.table(GSGameMapLayer.PROPS)
	for id: String in ids:
		var made := catalogue.instance(str(items[id]["prop"])) if catalogue != null else null
		if made == null:
			_say_missing(str(items[id]["prop"]))
			continue
		made.transform = transform_of(items[id]) * made.transform
		view.add_child(made)
	if ResourceLoader.exists(BATCHER):
		var batcher: RefCounted = (load(BATCHER) as GDScript).new()
		batcher.set("cell", cell)
		batcher.set("instance_cell", cell)
		var _n: Variant = batcher.call(&"batch", view)
	c["view"] = view
	add_child(view)


## The prop's collision at [param size] (physics shapes do not scale), a shape per mesh; empty when it has none. Copies at one size share it.
func _shapes_of(prop: String, size: Vector3) -> Array[Shape3D]:
	var key := "%s|%s" % [prop, size]
	if _shapes.has(key):
		return _shapes[key]
	var made: Array[Shape3D] = []
	for mesh: PackedVector3Array in _meshes_of(prop):
		var points := mesh.duplicate()
		for i in points.size():
			points[i] *= size
		if exact:
			var faces := ConcavePolygonShape3D.new()
			faces.backface_collision = size.x * size.y * size.z < 0.0  # mirrored: the faces point inwards
			faces.set_faces(points)
			made.append(faces)
		else:
			var hull := ConvexPolygonShape3D.new()
			hull.points = points
			made.append(hull)
	_shapes[key] = made
	return made


## The points of each of the prop's meshes in the prop's space: its triangles when [member exact], else its hull's corners.
func _meshes_of(prop: String) -> Array[PackedVector3Array]:
	if _meshes.has(prop):
		return _meshes[prop]
	var out: Array[PackedVector3Array] = []
	var root := catalogue.instance(prop) if catalogue != null else null
	if root == null:
		_say_missing(prop)
	else:
		_gather(root, root.transform, out)
		root.free()
	_meshes[prop] = out
	return out


func _gather(node: Node, at: Transform3D, out: Array[PackedVector3Array]) -> void:
	var mi := node as MeshInstance3D
	if mi != null and mi.mesh != null:
		var points := mi.mesh.get_faces()
		if not exact:
			var hull := mi.mesh.create_convex_shape(true, false)  # simplifying took 5 s over 72 props and cut up to 10 cm off
			points = hull.points if hull != null else PackedVector3Array()
		if not points.is_empty():
			out.append(at * points)
	for child in node.get_children():
		_gather(child, at * (child as Node3D).transform if child is Node3D else at, out)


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

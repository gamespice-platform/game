class_name GSGameMapLayerProps
extends Node3D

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
static var _hull_dirs := _directions()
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


## Builds for about [param budget_ms] (a prop, or a cell's drawing, is never split); 0 or less finishes. True when nothing is left.
func build_step(budget_ms: float) -> bool:
	var until := Time.get_ticks_usec() + int(budget_ms * 1000.0)
	while _next < _order.size():
		var id := _order[_next]
		_next += 1
		if not _waiting.erase(id):
			continue  # edited or removed since, so placed or gone already
		var items := _layer.table(GSGameMapLayer.PROPS)
		var key := _key_of(items[id])
		_place(id, items[id])
		if _next >= _order.size() or not items.has(_order[_next]) or _key_of(items[_order[_next]]) != key:
			_draw_cell(key)
			_dirty.erase(key)
			_built += 1
		if budget_ms > 0.0 and Time.get_ticks_usec() >= until:
			break
	if _next < _order.size():
		return false
	var done := _built
	_order.clear()
	_waiting.clear()
	_next = 0
	_built = 0
	set_process(false)
	_draw_dirty()
	if done > 0:
		rebuilt.emit(done)
	return true


## Finishes building and draws the changed cells now.
func flush() -> void:
	var _done := build_step(0.0)
	_draw_dirty()


func _process(_delta: float) -> void:
	var _done := build_step(frame_ms)


func _draw_dirty() -> void:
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


func _key_of(item: Dictionary) -> Vector3i:
	return Vector3i((GSGameMapLayer.vec(item["pos"]) / cell).floor())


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


func _place(id: String, item: Dictionary) -> void:
	var key := _key_of(item)
	if not _cells.has(key):
		_cells[key] = {"ids": {}, "owners": {}, "view": null, "body": null}
	_cells[key]["ids"][id] = true
	_cell_of[id] = key
	_dirty[key] = true
	if collisions and bool(item.get("collide", true)) and not _carried.has(id):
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
	var shapes := _shapes_of(item["prop"] as String, GSGameMapLayer.vec(item["scale"]))
	if shapes.is_empty():
		return
	var body: StaticBody3D = _cells[key]["body"]
	if body == null:
		body = StaticBody3D.new()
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
	var items := _layer.table(GSGameMapLayer.PROPS)
	for id: String in ids:
		if _carried.has(id):
			continue
		var prop: String = items[id]["prop"]
		var made := catalogue.instance(prop) if catalogue != null else null
		if made == null:
			_say_missing(prop)
			continue
		made.transform = transform_of(items[id]) * made.transform
		view.add_child(made)
	if _batcher != null:
		var batcher: RefCounted = _batcher.new()
		batcher.set("cell", cell)
		batcher.set("instance_cell", cell)
		var _n: Variant = batcher.call(&"batch", view)
	c["view"] = view
	add_child(view)


## The prop's collision at [param size] (physics shapes do not scale), a shape per mesh; empty when it has none. Copies at one size share it.
func _shapes_of(prop: String, size: Vector3) -> Array[Shape3D]:
	var by_size: Dictionary = _shapes.get_or_add(prop, {})
	if by_size.has(size):
		return by_size[size]
	var made: Array[Shape3D]
	var scaling := Transform3D(Basis.from_scale(size))
	for mesh: PackedVector3Array in _meshes_of(prop):
		var points: PackedVector3Array = scaling * mesh
		if exact:
			var faces := ConcavePolygonShape3D.new()
			faces.backface_collision = size.x * size.y * size.z < 0.0  # mirrored: the faces point inwards
			faces.set_faces(points)
			made.append(faces)
		else:
			var hull := ConvexPolygonShape3D.new()
			hull.points = _fewer(points, hull_tolerance) if hull_tolerance > 0.0 else points
			made.append(hull)
	by_size[size] = made
	return made


## The points of each of the prop's meshes in the prop's space: its triangles when [member exact], else its hull's corners.
func _meshes_of(prop: String) -> Array[PackedVector3Array]:
	if _meshes.has(prop):
		return _meshes[prop]
	var out: Array[PackedVector3Array]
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


## The six axes first, then the edge and corner directions.
static func _directions() -> Array[Vector3]:
	var dirs: Array[Vector3] = [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]
	for x: int in [-1, 0, 1]:
		for y: int in [-1, 0, 1]:
			for z: int in [-1, 0, 1]:
				if absi(x) + absi(y) + absi(z) > 1:
					dirs.append(Vector3(x, y, z).normalized())
	return dirs


## The corners of [param points] (a hull's) that keep it within [param tolerance] of itself along the 26 axis, edge and corner directions; the six axis extremes are always kept, so the box stays as big.
static func _fewer(points: PackedVector3Array, tolerance: float) -> PackedVector3Array:
	var far := PackedVector3Array()
	var have := PackedFloat32Array()
	for dir in _hull_dirs:
		var best := points[0]
		for p in points:
			if p.dot(dir) > best.dot(dir):
				best = p
		far.append(best)
		have.append(-INF)
	var kept := PackedVector3Array()
	var next := 0
	while next >= 0:
		var corner := far[next]
		kept.append(corner)
		var worst := tolerance
		next = -1
		for i in _hull_dirs.size():
			have[i] = maxf(have[i], corner.dot(_hull_dirs[i]))
			var short := INF if i < 6 else far[i].dot(_hull_dirs[i]) - have[i]
			if short > worst and not kept.has(far[i]):
				next = i
				worst = short
	return kept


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

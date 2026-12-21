extends RefCounted

## One drag of a handle or of the selected objects in the map editor. The outlines follow the mouse; the objects move once, in [method finish], so a drag is one undo step and one write.

const Model := preload("gs_game_map_edit_model.gd")
const Gizmo := preload("gs_game_map_edit_gizmo.gd")
const MIN_SIZE := 0.1

var model: Model = null
var gizmo: Gizmo = null
## Callable(from, dir) -> {position, normal} or {}: what the cursor points at.
var ray_fn: Callable = Callable()
var handle := ""

var _base: Array[Dictionary] = []
var _at := Vector3.ZERO
var _grab := 0.0
var _delta := Vector3.ZERO
var _turn := 0.0
var _size := Vector3.ZERO


func active() -> bool:
	return not handle.is_empty()


## Starts dragging [param with] (a gizmo handle, or `body`) from [param from] along [param dir].
func begin(with: String, from: Vector3, dir: Vector3) -> bool:
	var shape := gizmo.primary_shape()
	if shape.is_empty():
		return false
	_base = gizmo.shapes.duplicate(true)
	_at = shape["pos"]
	_size = shape["size"]
	_delta = Vector3.ZERO
	_turn = 0.0
	handle = with
	_grab = _reading(from, dir)
	if is_nan(_grab):
		handle = ""
	return active()


## The measure the handle changes: metres along its axis, or degrees around the object.
func _reading(from: Vector3, dir: Vector3) -> float:
	if handle.begins_with("move_") and handle != "move_ground":
		return Gizmo.along_axis(from, dir, _at, Gizmo.AXES[_axis()])
	if handle.begins_with("size_"):
		return Gizmo.along_axis(from, dir, _at + Vector3.UP * (0.0 if _axis() == 1 else _size.y * 0.5), _size_axis())
	if handle == "turn":
		var hit: Variant = Gizmo.on_ground(from, dir, _at)
		return Gizmo.yaw_to(_at, hit as Vector3) if hit is Vector3 else NAN
	return 0.0


func _axis() -> int:
	return "xyz".find(handle.right(1))


func _size_axis() -> Vector3:
	return Basis(Vector3.UP, deg_to_rad(float(gizmo.primary_shape().get("yaw", 0.0)))) * Gizmo.AXES[_axis()]


## Follows the cursor; the text says what it would do.
func update(from: Vector3, dir: Vector3) -> String:
	var now := _reading(from, dir)
	if is_nan(now):
		return ""
	if handle == "turn":
		var yaw := float(gizmo_base().get("yaw", 0.0))
		var to := yaw + now - _grab
		if model.snap_on and model.angle > 0.0:
			to = snappedf(to, model.angle)
		_turn = wrapf(to - yaw, -180.0, 180.0)
		_preview()
		return "turn %d deg" % roundi(_turn)
	if handle.begins_with("size_"):
		_drag_size(now - _grab)
		_preview()
		return "size %.2f x %.2f x %.2f" % [_size.x, _size.y, _size.z]
	var goal := _goal(from, dir, now - _grab)
	_delta = goal - _at
	_preview()
	return "move %.2f, %.2f, %.2f" % [_delta.x, _delta.y, _delta.z]


func gizmo_base() -> Dictionary:
	for shape in _base:
		if bool(shape.get("primary", false)):
			return shape
	return {}


func _drag_size(by: float) -> void:
	var axis := _axis()
	var was: Vector3 = gizmo_base()["size"]
	# The base stays where it is, so a side grows on both sides and the top only up.
	var to := was[axis] + by * (1.0 if axis == 1 else 2.0)
	if model.snap_on and model.grid > 0.0:
		to = snappedf(to, model.grid)
	_size = was
	_size[axis] = maxf(to, MIN_SIZE)


func _goal(from: Vector3, dir: Vector3, by: float) -> Vector3:
	if handle.begins_with("move_") and handle != "move_ground":
		var axis := _axis()
		var goal := _at + Gizmo.AXES[axis] * by
		if model.snap_on and model.grid > 0.0:
			goal[axis] = snappedf(goal[axis], model.grid)
		return goal
	if handle == "move_ground" or gizmo.flat:
		var hit: Variant = Gizmo.on_ground(from, dir, _at, Vector3.BACK if gizmo.flat else Vector3.UP)
		return model.snapped_on_ground(hit as Vector3) if hit is Vector3 else _at + _delta
	var found: Dictionary = ray_fn.call(from, dir) if ray_fn.is_valid() else {}
	return model.snapped_on_ground(found["position"]) if found.has("position") else _at + _delta


func _preview() -> void:
	var by := Basis(Vector3.UP, deg_to_rad(_turn))
	for i in gizmo.shapes.size():
		var was := _base[i]
		var shape := gizmo.shapes[i]
		shape["pos"] = _at + by * ((was["pos"] as Vector3) - _at) + _delta
		if bool(was.get("turns", false)):
			shape["yaw"] = float(was["yaw"]) + _turn
		if bool(was.get("primary", false)) and handle.begins_with("size_"):
			shape["size"] = _size
			shape["box"] = AABB(Vector3(-_size.x * 0.5, 0.0, -_size.z * 0.5), _size)
	gizmo.queue_redraw()


## Writes the result; false when nothing changed or it was refused.
func finish() -> bool:
	var with := handle
	handle = ""
	if with.is_empty():
		return false
	if with == "turn":
		return not is_zero_approx(_turn) and model.turn_by(_turn)
	if with.begins_with("size_"):
		return _size != (gizmo_base()["size"] as Vector3) and model.place(model.primary(), {"size": _size})
	return not _delta.is_zero_approx() and model.move_by(_delta)


func cancel() -> void:
	handle = ""

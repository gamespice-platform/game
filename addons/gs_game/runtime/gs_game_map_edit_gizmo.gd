extends Control

## The map editor's drawing over the world: the outline of every selected object, the name of the one under the mouse, and the primary object's handles (three move axes, the ground square, the turn ring, the size knobs). It only draws and says which handle is under the mouse; the shell drags.

const Look := preload("gs_game_map_edit_look.gd")
const AXES: Array[Vector3] = [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
const AXIS_TOKENS: Array[StringName] = [&"danger", &"good", &"accent"]
## Handle names: `move_x/y/z`, `move_ground`, `turn`, `size_x/y/z`.
const GRAB := 9.0
const REACH := 90.0
const RING_STEPS := 40
const EDGES: Array[Vector2i] = [Vector2i(0, 1), Vector2i(0, 2), Vector2i(1, 3), Vector2i(2, 3), Vector2i(4, 5), Vector2i(4, 6),
	Vector2i(5, 7), Vector2i(6, 7), Vector2i(0, 4), Vector2i(1, 5), Vector2i(2, 6), Vector2i(3, 7)]

var look: Look = null
var camera: Camera3D = null
## A 2D game's plane: its x and y only, no turning.
var flat := false
## [{pos, yaw, box: AABB, primary: bool, turns: bool, resizes: bool, size: Vector3}] in drawing order.
var shapes: Array[Dictionary] = []
## [{pos: Vector3, text: String}]: what each object is, written over it, so markers of one colour can be told apart.
var tags: Array[Dictionary] = []
## Tags farther from the camera than this many metres are not drawn; 0 draws them all.
var tag_distance := 40.0
var hover_shape: Dictionary = {}
var hover_text := ""
## The mouse is captured and the player walks: what is placed goes where the cross in the middle points.
var crosshair := false
var hot := ""
## The rectangle being dragged, in this control's pixels.
var marquee := Rect2()

var _seen := Transform3D()
var _seen_size := 0.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _process(_delta: float) -> void:
	if camera == null or not is_instance_valid(camera) or not camera.is_inside_tree():
		return
	var at := camera.global_transform
	var extent := camera.size if camera.projection == Camera3D.PROJECTION_ORTHOGONAL else camera.fov
	if at != _seen or extent != _seen_size:
		_seen = at
		_seen_size = extent
		queue_redraw()


func ready_camera() -> bool:
	return camera != null and is_instance_valid(camera) and camera.is_inside_tree()


func primary_shape() -> Dictionary:
	for shape in shapes:
		if bool(shape.get("primary", false)):
			return shape
	return {}


# --- geometry ---

## How far along [param axis] from [param origin] the ray passes closest; NAN when they are parallel.
static func along_axis(from: Vector3, dir: Vector3, origin: Vector3, axis: Vector3) -> float:
	var d := dir.normalized()
	var a := axis.normalized()
	var b := d.dot(a)
	var spread := 1.0 - b * b
	if spread < 0.0001:
		return NAN
	var w := from - origin
	return (w.dot(a) - b * w.dot(d)) / spread


## Where the ray meets the level plane through [param origin]; null when it does not.
static func on_ground(from: Vector3, dir: Vector3, origin: Vector3, normal: Vector3 = Vector3.UP) -> Variant:
	var fall := dir.dot(normal)
	if absf(fall) < 0.0001:
		return null
	var t := (origin - from).dot(normal) / fall
	return from + dir * t if t > 0.0 else null


## The yaw in degrees an object at [param origin] has when it faces [param at] (0 looks along -z).
static func yaw_to(origin: Vector3, at: Vector3) -> float:
	var flat_way := at - origin
	return fposmod(rad_to_deg(atan2(-flat_way.x, -flat_way.z)), 360.0)


## Metres per handle at the primary object, so the handles keep one size on screen.
func handle_length(at: Vector3) -> float:
	if not ready_camera():
		return 1.0
	var height := maxf(camera.get_viewport().get_visible_rect().size.y, 1.0)
	var part := REACH * _unit() / height
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		return camera.size * part
	var depth := maxf((at - camera.global_position).dot(-camera.global_transform.basis.z), camera.near * 2.0)
	return 2.0 * depth * tan(deg_to_rad(camera.fov) * 0.5) * part


func _unit() -> float:
	return look.unit if look != null else 1.0


## Handle name -> world position of its knob, for the primary object.
func handles() -> Dictionary[String, Vector3]:
	var out: Dictionary[String, Vector3] = {}
	var shape := primary_shape()
	if shape.is_empty():
		return out
	var at: Vector3 = shape["pos"]
	var reach := handle_length(at)
	out["move_x"] = at + Vector3.RIGHT * reach
	out["move_y"] = at + Vector3.UP * reach
	if not flat:
		out["move_z"] = at + Vector3.BACK * reach
		if bool(shape.get("turns", false)):
			out["turn"] = at + _turned(shape) * (Vector3.FORWARD * reach * 1.35)
	if bool(shape.get("resizes", false)):
		var size: Vector3 = shape["size"]
		var turned := _turned(shape)
		out["size_x"] = at + turned * Vector3(size.x * 0.5, size.y * 0.5, 0.0)
		out["size_y"] = at + Vector3.UP * size.y
		if not flat:
			out["size_z"] = at + turned * Vector3(0.0, size.y * 0.5, size.z * 0.5)
	out["move_ground"] = at
	return out


func _turned(shape: Dictionary) -> Basis:
	return Basis(Vector3.UP, deg_to_rad(float(shape.get("yaw", 0.0))))


## The handle under [param at] (this control's pixels), "" for none. An axis is grabbed anywhere along its line.
func handle_at(at: Vector2) -> String:
	if not ready_camera():
		return ""
	var shape := primary_shape()
	if shape.is_empty() or camera.is_position_behind(shape["pos"]):
		return ""
	var reach := GRAB * _unit()
	var knobs := handles()
	for handle: String in ["size_x", "size_y", "size_z", "turn", "move_ground"]:
		if knobs.has(handle) and not camera.is_position_behind(knobs[handle]) and _screen(knobs[handle]).distance_to(at) <= reach:
			return handle
	var centre := _screen(shape["pos"])
	for handle: String in ["move_x", "move_y", "move_z"]:
		if not knobs.has(handle) or camera.is_position_behind(knobs[handle]):
			continue
		if Geometry2D.get_closest_point_to_segment(at, centre, _screen(knobs[handle])).distance_to(at) <= reach * 0.7:
			return handle
	return ""


## The canvas position of a world point. The 3D view may be drawn at another size than the canvas.
func _screen(at: Vector3) -> Vector2:
	var view := camera.get_viewport().get_visible_rect().size
	return camera.unproject_position(at) * (size / view if view.x > 0.0 and view.y > 0.0 else Vector2.ONE)


## The world ray under a point of this control.
func ray_at(at: Vector2) -> Array[Vector3]:
	var view := camera.get_viewport().get_visible_rect().size
	var spot := at * (view / size if size.x > 0.0 and size.y > 0.0 else Vector2.ONE)
	return [camera.project_ray_origin(spot), camera.project_ray_normal(spot)]


## Whether a world point is on screen inside [param area].
func inside(at: Vector3, area: Rect2) -> bool:
	return ready_camera() and not camera.is_position_behind(at) and area.has_point(_screen(at))


# --- drawing ---

func _draw() -> void:
	if not ready_camera() or look == null:
		return
	var font := look.mono() if look.mono() != null else get_theme_default_font()
	if not hover_shape.is_empty():
		_draw_box(hover_shape, look.colour(&"text", 0.6), 1.0)
		if not camera.is_position_behind(hover_shape["pos"]):
			_draw_tag(font, _screen(hover_shape["pos"]), hover_text)
	for tag in tags:
		var at: Vector3 = tag["pos"]
		if not camera.is_position_behind(at) and (tag_distance <= 0.0 or camera.global_position.distance_to(at) <= tag_distance):
			_draw_tag(font, _screen(at), str(tag["text"]))
	for shape in shapes:
		var main := bool(shape.get("primary", false))
		_draw_box(shape, look.colour(&"highlight" if main else &"accent"), 2.0 if main else 1.5)
	_draw_handles()
	if crosshair:
		var mid := size * 0.5
		for way: Vector2 in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
			draw_line(mid + way * 4.0 * _unit(), mid + way * 11.0 * _unit(), look.colour(&"highlight"), 2.0 * _unit(), true)
	if marquee.has_area():
		draw_rect(marquee, look.colour(&"accent", 0.12))
		draw_rect(marquee, look.colour(&"accent", 0.8), false, 1.0)


func _draw_tag(font: Font, at: Vector2, text: String) -> void:
	var text_px := look.text_size(3)
	var extent := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, text_px)
	var box := Rect2(at + Vector2(12.0, 8.0) * look.unit, extent + Vector2(10.0, 4.0) * look.unit)
	draw_rect(box, look.colour(&"background"))
	draw_string(font, box.position + Vector2(5.0 * look.unit, 2.0 * look.unit + font.get_ascent(text_px)), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, text_px, look.colour(&"text"))


func _line(a: Vector3, b: Vector3, tint: Color, width: float) -> void:
	if not camera.is_position_behind(a) and not camera.is_position_behind(b):
		draw_line(_screen(a), _screen(b), tint, width * look.unit, true)


func _draw_box(shape: Dictionary, tint: Color, width: float) -> void:
	var box: AABB = shape["box"]
	var turned := _turned(shape)
	var at: Vector3 = shape["pos"]
	for edge in EDGES:
		_line(at + turned * box.get_endpoint(edge.x), at + turned * box.get_endpoint(edge.y), tint, width)


func _handle_tint(handle: String, token: StringName) -> Color:
	return look.colour(&"highlight") if handle == hot else look.colour(token)


func _draw_handles() -> void:
	var shape := primary_shape()
	if shape.is_empty() or camera.is_position_behind(shape["pos"]):
		return
	var at: Vector3 = shape["pos"]
	var knobs := handles()
	for i in AXES.size():
		var handle := "move_%s" % "xyz"[i]
		if knobs.has(handle):
			var tint := _handle_tint(handle, AXIS_TOKENS[i])
			_line(at, knobs[handle], tint, 3.0)
			if not camera.is_position_behind(knobs[handle]):
				draw_circle(_screen(knobs[handle]), 5.0 * look.unit, tint)
	if knobs.has("turn"):
		_draw_ring(at, at.distance_to(knobs["turn"]), _handle_tint("turn", &"tag_warn"))
		if not camera.is_position_behind(knobs["turn"]):
			draw_circle(_screen(knobs["turn"]), 6.0 * look.unit, _handle_tint("turn", &"tag_warn"))
	for handle: String in ["size_x", "size_y", "size_z", "move_ground"]:
		if knobs.has(handle) and not camera.is_position_behind(knobs[handle]):
			var half := Vector2.ONE * 5.0 * look.unit
			draw_rect(Rect2(_screen(knobs[handle]) - half, half * 2.0), _handle_tint(handle, &"text"))


func _draw_ring(at: Vector3, radius: float, tint: Color) -> void:
	var last := at + Vector3.FORWARD * radius
	for i in range(1, RING_STEPS + 1):
		var next := at + Vector3.FORWARD.rotated(Vector3.UP, TAU * i / RING_STEPS) * radius
		_line(last, next, tint, 1.5)
		last = next

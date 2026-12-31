extends GSSimMapEditGizmo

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

extends RefCounted

## One family of objects in the map editor (spawns, world items, timer zones, props). The editor owns the list, the selection, the handles, the inspector, grouped undo and the keys; a provider owns the objects and how they are stored.
##
## An addon adds its objects by extending this script by path (no class_name, so nothing re-imports) and handing an instance to [method GSGameMapEditMode.register_provider]; the mode is the node in the group `gs_map_edit`. Every method has a harmless default: override what the objects can do.

## Rows, values or history changed (an edit here, a refresh from the server): the editor reads the provider again.
signal changed
## A line for the status bar ("saved", "the server refused it").
signal status(text: String)
## The provider picked objects itself (a key of its own added one): the editor selects them.
signal selection_wanted(ids: PackedStringArray)

const TYPE_TEXT := "text"
const TYPE_NUMBER := "number"
const TYPE_BOOL := "bool"
const TYPE_CHOICE := "choice"
const TYPE_INFO := "info"

## What the editor is open on, set by [method attach]: `camera` (Camera3D), `ray_fn` (Callable(from, dir) -> {position, normal} or {}), `map_id` (String), `world` (Node the map is under).
var context: Dictionary = {}


## A short stable id, unique in the editor ("timer_zones").
func id() -> String:
	return ""


## The tab's name ("Zones").
func title() -> String:
	return id().capitalize()


## Why the player cannot edit these objects now, in words they can read; empty when they can.
func refuse_reason() -> String:
	return ""


## The editor opened with this provider ([param with] becomes [member context]). Load the objects here.
func attach(with: Dictionary) -> void:
	context = with


## The editor closed: free whatever [method attach] made.
func detach() -> void:
	context = {}


## The tab was opened (true) or left (false); draw the objects brighter or not at all.
func set_shown(_on: bool) -> void:
	pass


# --- the objects ---

## What the palette offers: [{id, label}], plus an optional `hint` (tooltip) and `icon` (Texture2D).
func kinds() -> Array[Dictionary]:
	return []


## Every object: [{id: String, name: String, kind: String, team: String, pos: Vector3, disabled: bool}]. `kind` and `team` feed the filters; an optional `tag` is written in the world over the object, `tag_lift` metres up (2).
func rows() -> Array[Dictionary]:
	return []


## Where an object is: {pos: Vector3, yaw: float (degrees), size: Vector3 (ZERO = no size), turns: bool, resizes: bool}; {} for an unknown id. `pos` is the middle of the object's base.
func placement(_id: String) -> Dictionary:
	return {}


## Moves, turns or resizes in one stored edit; [param to] holds only what changes of `pos`, `yaw` and `size`. The editor calls it once, when a drag ends.
func place(_id: String, _to: Dictionary) -> bool:
	return false


## The box the editor outlines and clicks on, around `pos` before the yaw is applied.
func outline(object_id: String) -> AABB:
	var size: Vector3 = placement(object_id).get("size", Vector3.ZERO)
	if size == Vector3.ZERO:
		size = Vector3(0.8, 1.8, 0.8)
	return AABB(Vector3(-size.x * 0.5, 0.0, -size.z * 0.5), size)


## Adds an object of palette entry [param kind] standing at [param pos], facing along [param facing]; its id, or "" when refused.
func create(_kind: String, _pos: Vector3, _facing: Vector3) -> String:
	return ""


## A copy of an object with its base at [param pos]; the new id, or "".
func duplicate_object(_id: String, _pos: Vector3) -> String:
	return ""


func remove(_id: String) -> bool:
	return false


## The inspector's rows: [{key, label, type, value}] with `type` one of the TYPE_ constants; a number may give `step`, `min` and `max`, a choice gives `options`: [{value, label}]. Position, turn and size are the editor's own rows.
func properties(_id: String) -> Array[Dictionary]:
	return []


func set_property(_id: String, _key: String, _value: Variant) -> bool:
	return false


## The selected ids changed (the last is the primary one).
func selection_changed(_ids: PackedStringArray) -> void:
	pass


## Whether palette entry [param kind] is a box drawn from two corners: the first click sets one, the box follows the crosshair, the second sets the other. The object must then take `pos` and `size` in [method place].
func draws_area(_kind: String) -> bool:
	return false


## The least height of a box of [param kind] drawn from two corners, metres.
func area_height(_kind: String) -> float:
	return 3.0


## Ids of the editor's own tabs this provider covers, which are then not opened ("map_zone").
func replaces() -> PackedStringArray:
	return PackedStringArray()


## A key the editor does not use itself; true when it was this provider's.
func handle_key(_key: InputEventKey) -> bool:
	return false


## Extra lines for the key hints: [[key, what it does]].
func key_hints() -> Array[PackedStringArray]:
	return []


# --- history and storage ---

## One step per stored edit. The editor counts them, so one action on several objects undoes at once.
func undo() -> bool:
	return false


func redo() -> bool:
	return false


func undo_count() -> int:
	return 0


func redo_count() -> int:
	return 0


## Whether edits would be lost on closing; false for a provider that stores every edit as it is made.
func dirty() -> bool:
	return false


## Stores the edits; "" or why not.
func save() -> String:
	return ""


## Back to the last save (or to how the objects were when the editor opened, for one that stores at once); "" or why not.
func revert() -> String:
	while undo_count() > 0:
		if not undo():
			return "could not undo every edit"
	return ""


## The objects as JSON text for a file or the clipboard; "" when there is nothing to export.
func export_text() -> String:
	return ""


## Takes the text of [method export_text]; "" or why not. Nothing changes on a failure.
func import_text(_text: String) -> String:
	return "%s cannot be imported" % title()

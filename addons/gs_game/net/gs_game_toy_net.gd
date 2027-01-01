class_name GSGameToyNet
extends GSNetBehaviour

## One of the map's toys on the wire (GameSpice Props' [GSPropToy]): where its moving part is and how it is turned, whether it is on, and how often it has been used. Eleven games had each written this file; the code of all of them is the same.
## The server's physics, never predicted: rigid-body solvers differ across machines, so the client's toy is frozen and posed from these ([method GSPropToy.show_state]). Paired by index: both ends build the same toys in map order, so a TOYS event carries only net ids; a client registers a toy before its map is built because a snapshot is read no further than its first unknown entity. Use count, not a use event: a honk or bounce moves [member net_count] by one (eight bits, wraps) and the client plays the sound when it moves, so a lost packet costs a late sound.
## [member toy] is duck-typed (GameSpice Props is not a dependency): it needs [code]state_transform()[/code], [code]on[/code], [code]count[/code] and [code]show_state(position, rotation, on, count)[/code], which [GSPropToy] has.

var toy: Object = null

var net_position: Vector3 = Vector3.ZERO
var net_rotation: Quaternion = Quaternion.IDENTITY
var net_on: bool = false
var net_count: int = 0

## Whether a state has arrived: before one the fields are zero, and a toy posed from them would jump to the world's origin.
var _seen: bool = false


## `GSSimBodyMirror`: reads every toy into its behaviour and poses a client's from it (a toy that overrides [code]show_state[/code] or [code]state_transform[/code] still has its own called). Null without gs-sim.
static var _mirror: Object = null


# hot-script: rules runs on a request, a roster change or a map load. Per-tick work here: WRITE IT IN RUST.
static func mirror() -> Object:
	if _mirror == null and ClassDB.class_exists(&"GSSimBodyMirror"):
		_mirror = ClassDB.instantiate(&"GSSimBodyMirror")

	return _mirror



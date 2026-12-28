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


static func mirror() -> Object:
	if _mirror == null and ClassDB.class_exists(&"GSSimBodyMirror"):
		_mirror = ClassDB.instantiate(&"GSSimBodyMirror")

	return _mirror


func _register_net_vars() -> void:
	var native := mirror()

	if native != null:
		native.call(&"bind", self, "gs_game_toy_net.gd", &"toy")  # perf-lint: allow dynamic_call once per toy

	replicate(&"net_position", GSNetVar.Type.VECTOR3_POSITION).interpolated()
	# Nine bits an element, under a degree: nobody lines a ball up to a degree.
	replicate(&"net_rotation", GSNetVar.Type.QUATERNION).bits(9).interpolated()
	replicate(&"net_on", GSNetVar.Type.BOOL)
	replicate(&"net_count", GSNetVar.Type.UINT).bits(8)


## Authority only: the toy's state into the replicated fields, once on registration. A bridge reads all of its toys every tick with [method pull_list].
func pull() -> void:
	var native := mirror()

	if native != null:
		native.call(&"pull", self)  # perf-lint: allow dynamic_call once per toy


## Every toy in [param nets], in one call before the snapshot. A script that overrides [method pull] still has its own called.
static func pull_list(nets: Array) -> void:
	var native := mirror()

	if native != null:
		native.call(&"pull_list", nets)  # perf-lint: allow dynamic_call one call a tick

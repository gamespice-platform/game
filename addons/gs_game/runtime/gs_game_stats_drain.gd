extends Node

## Under a module that binds `stats_report`: a planned quit waits (bounded) for the numbers not filed yet, and a backbone client that
## registers after the module loaded switches the report on.

const CHANNEL := "game.stats"
const NODE_NAME := "StatsDrain"
const CLIENT_SERVICE := &"gs_backbone_client"
## Seconds a quit waits at most; a site that does not answer must not hold the restart.
const DEADLINE := 6.0

## Runs the switch again as it stands now.
var reapply: Callable = Callable()
## func() -> Array: the stats tracker, the achievement tracker and the game's own leaderboard manager in use, each or null.
var find_trackers: Callable = Callable()
var deadline := DEADLINE

var _server: Object = null
var _open := 0


## Puts the drain under [param module], or updates the one it has. Null without a server.
static func attach(module: Node, server: Object, p_reapply: Callable, p_find_trackers: Callable) -> Node:
	if module == null or server == null:
		return null
	var held := module.get_node_or_null(NODE_NAME)
	if held == null:
		held = (load("res://addons/gs_game/runtime/gs_game_stats_drain.gd") as GDScript).new()
		held.name = NODE_NAME
		held.set(&"_server", server)
		module.add_child(held)
	held.set(&"reapply", p_reapply)
	held.set(&"find_trackers", p_find_trackers)
	return held


func _enter_tree() -> void:
	GSRegistry.signals().service_registered.connect(_on_service)
	if is_instance_valid(_server) and "drain_fns" in _server:
		var drains: Array[Callable] = _server.get(&"drain_fns")
		if not drains.has(drain):
			drains.append(drain)


func _exit_tree() -> void:
	GSRegistry.signals().service_registered.disconnect(_on_service)
	if is_instance_valid(_server) and "drain_fns" in _server:
		var drains: Array[Callable] = _server.get(&"drain_fns")
		drains.erase(drain)


## Files everything still held, all at once, and returns when it is done or [member deadline] passed.
func drain() -> void:
	var found: Array = find_trackers.call() if find_trackers.is_valid() else [null, null, null]
	var tracker: Object = found[0]
	var boards: Node = (tracker as Node).get_node_or_null("Boards") if tracker is Node else null
	var module := get_parent()
	_start(tracker, &"flush")
	_start(boards, &"drain")
	_start(found[1], &"drain")
	_file_boards(found[2])
	_file_points(module.get(&"points") if module != null and "points" in module else null)

	var until := Time.get_ticks_msec() + int(deadline * 1000.0)
	while _open > 0 and Time.get_ticks_msec() < until and is_inside_tree():
		await get_tree().process_frame
	if _open > 0:
		GSLog.warn(CHANNEL, "quitting with player numbers not filed", {"waited_sec": deadline, "unfinished": _open})


## The entries a game's own boards still hold, when they report at all.
func _file_boards(manager: Object) -> void:
	if manager != null and bool(manager.get(&"report_to_backbone")):
		_start(manager.get(&"reporter"), &"flush_all")


## Not awaited by its caller, so one that never answers cannot hold the others.
func _start(target: Variant, method: StringName) -> void:
	if not is_instance_valid(target) or not (target as Object).has_method(method):
		return
	_open += 1
	await (target as Object).call(method)
	_open -= 1


## A flush answers at once while the reporter's own is in flight, so this goes on until nothing is pending or one fails.
func _file_points(points: Variant) -> void:
	if not is_instance_valid(points) or not (points as Object).has_method(&"pending"):
		return
	_open += 1
	while is_instance_valid(points) and is_inside_tree() and int((points as Object).call(&"pending")) > 0:
		var res: GSResult = await (points as Object).call(&"flush")
		if not res.ok:
			break
		await get_tree().process_frame
	_open -= 1


func _on_service(service: StringName, _instance: Object) -> void:
	# Deferred: the client registers from inside its own start().
	if service == CLIENT_SERVICE and reapply.is_valid():
		reapply.call_deferred()

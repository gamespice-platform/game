class_name GSGameScenePrewarm
extends Node

## The first-spawn prewarm, one line in a game's client once its effects exist:
## [code]GSGameScenePrewarm.start(platform, paths, fx.break_fx.warm_items())[/code]. Every spawnable scene a game names is loaded on the loader threads
## (ResourceLoader.load_threaded_request, all at once) and kept; each unique mesh and material it draws is read from its scene state
## (no instance, no script runs) and handed to the load gate ([method GSLoadGate.warm_up]) so its pipeline compiles under the cover.
## A model or scene a prop's script loads at spawn from a res:// path property ([code]model_path[/code]) is followed and loaded too. The first crate in
## smash-copter otherwise held a frame 165 ms, the first wood break in buses-from-hell 76 ms (staging02, perf-first-spawn-1).
## Launch option `cl_prewarm 0` turns it off; `cl_prewarm_timeout_s` overrides the load wait (0 = unlimited). The node lives under the
## client as `ScenePrewarm` and keeps what it loaded, so each first spawn finds its scene in the cache.

const CHANNEL := "game.client.prewarm"
## The gate reason held while the scenes load.
const HOLD := &"scene_prewarm"
const NODE_NAME := &"ScenePrewarm"

## A [method run] ended: [param scenes] loaded this time.
signal finished(scenes: int)

## Seconds to wait on the threaded loads before leaving the rest to first use; 0 is unlimited. `cl_prewarm_timeout_s` beats it.
@export var timeout_sec: float = 20.0
## The scenes loaded, by path.
var kept: Dictionary = {}

var _pending := PackedStringArray()
var _found := PackedStringArray()
var _loaded: Array[PackedScene] = []
var _warm: Array[Resource] = []
var _gate: GSLoadGate = null
var _running := false
var _began := 0


## The unique `scene_path` of each of [param defs] (catalogue defs of any class; ones without one are skipped), in order.
static func scene_paths(defs: Array) -> PackedStringArray:  # perf-lint: allow untyped_array defs of any class, once at load
	var out := PackedStringArray()
	for def: Variant in defs:
		if not (def is Object):
			continue
		var path: Variant = (def as Object).get(&"scene_path")
		if path is String and path != "" and not out.has(path):
			out.append(path)
	return out


## Whether the launch options leave the prewarm on.
static func enabled() -> bool:
	return GSLoadBudget.launch_value("cl_prewarm") != "0"


## Seconds to wait on the threaded loads: `cl_prewarm_timeout_s` when given, else [param fallback]. 0 is unlimited.
static func wait_sec_for(fallback: float) -> float:
	var v := GSLoadBudget.launch_value("cl_prewarm_timeout_s")
	return maxf(0.0, float(v)) if v.is_valid_float() else fallback


## The prewarm node under [param client], made on first use.
static func of(client: GSGameClient) -> GSGameScenePrewarm:
	var found := client.get_node_or_null(NodePath(NODE_NAME)) as GSGameScenePrewarm
	if found == null:
		found = GSGameScenePrewarm.new()
		found.name = NODE_NAME
		client.add_child(found)
	return found


## Loads [param paths] threaded under [param client] (kept by its prewarm node) and warms what they draw plus [param items] under
## its gate, held as [constant HOLD] while it is still closed. With the gate already open the items are drawn by a
## [GSRenderWarmup] under the viewport camera instead. Headless only loads (nothing is drawn). Fire and forget; the node's
## [signal finished] says when it is done. Null when off or without a client.
static func start(client: GSGameClient, paths: PackedStringArray, items: Array[Resource] = []) -> GSGameScenePrewarm:
	if client == null or not enabled():
		return null
	var node := of(client)
	node.run(client.gate, paths, items)
	return node


## [method start] on this node: [param gate] may be null. A second call while one runs joins it (one [signal finished]).
func run(gate: GSLoadGate, paths: PackedStringArray, items: Array[Resource]) -> void:
	if not _running:
		_running = true
		_began = Time.get_ticks_msec()
		_loaded.clear()
		_warm = []  # perf-lint: allow alloc once at load
		_gate = gate if gate != null and is_instance_valid(gate) and not gate.is_open() else null
		if _gate != null:
			_gate.hold(HOLD, "Preparing props")
	_warm.append_array(items)
	for path: String in paths:
		_request(path)
	set_process(true)  # polled from the next frame, so finished never fires before the caller can await it


func _ready() -> void:
	set_process(_running)


## Polls the threaded loads once a frame (the loader threads do the work) and finishes when all are in or the wait ran out.
func _process(_delta: float) -> void:
	for i in range(_pending.size() - 1, -1, -1):
		var path := _pending[i]
		var status := ResourceLoader.load_threaded_get_status(path)
		if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			continue
		_pending.remove_at(i)
		var scene := ResourceLoader.load_threaded_get(path) as PackedScene if status == ResourceLoader.THREAD_LOAD_LOADED else null
		if scene == null:
			GSLog.warn(CHANNEL, "scene failed to load", {"path": path})
			continue
		kept[path] = scene
		_loaded.append(scene)
		if _running:  # once per scene as it arrives, never per frame
			GSGameScenePrewarm.collect_scene(scene, _warm, _found)
	for path: String in _found:  # the models the scenes name, loaded in the same wait
		_request(path)
	_found.clear()
	if not _running:  # past the wait: only collecting the late loads
		_finish()
		return
	var wait_sec := wait_sec_for(timeout_sec)
	if not _pending.is_empty() and (wait_sec <= 0.0 or (Time.get_ticks_msec() - _began) / 1000.0 < wait_sec):
		return
	if not _pending.is_empty():
		GSLog.warn(CHANNEL, "prewarm load wait ran out; the rest load on first use", {"left": _pending, "sec": wait_sec})
	_finish()


func _finish() -> void:
	set_process(not _pending.is_empty())  # a late load is still collected (kept) so the loader never holds it at exit
	if not _running:
		return
	_running = false
	if _gate != null and is_instance_valid(_gate):
		_gate.warm_up(_warm)
		_gate.release(HOLD)
	elif not _warm.is_empty() and not GSPlatform.is_headless() and is_inside_tree():
		draw_now(get_parent(), _warm)
	_gate = null
	GSLog.debug(CHANNEL, "prewarmed", {"scenes": _loaded.size(), "items": _warm.size(), "msec": Time.get_ticks_msec() - _began})
	var count := _loaded.size()
	_loaded.clear()
	_warm = []  # perf-lint: allow alloc once at load
	finished.emit(count)


## Starts the threaded load of [param path] unless it is kept, already loading or missing.
func _request(path: String) -> void:
	if kept.has(path) or _pending.has(path) or not ResourceLoader.exists(path):
		return
	# No sub-threads: sub-threaded loads left 2-3 RefCounted alive at exit (ObjectDB leak report); load time is unchanged.
	if ResourceLoader.load_threaded_request(path, "PackedScene", false) == OK:
		_pending.append(path)
	else:
		GSLog.warn(CHANNEL, "threaded load refused", {"path": path})


## Freed mid-load: every request still on the loader threads is collected (it would otherwise outlive the tree) and the gate let go.
func _notification(what: int) -> void:
	if what != NOTIFICATION_PREDELETE:
		return
	for path: String in _pending:
		var _scene := ResourceLoader.load_threaded_get(path)
	_pending.clear()
	if _gate != null and is_instance_valid(_gate):
		_gate.release(HOLD)


## What [param scene] draws, read from its scene state without instancing it (no script runs, nothing to free): each mesh a node
## sets (with its surface materials) and each material, into [param into] once; instanced sub-scenes and PackedScene values are walked
## too. A res:// model or scene path in a string property (a prop script's [code]model_path[/code]) goes to [param paths] to be loaded.
static func collect_scene(scene: PackedScene, into: Array[Resource], paths: PackedStringArray = PackedStringArray()) -> void:
	var walked := {}
	var stack: Array[PackedScene] = [scene]
	while not stack.is_empty():
		var packed: PackedScene = stack.pop_back()
		if packed == null or walked.has(packed):
			continue
		walked[packed] = true
		var state := packed.get_state()
		for n in state.get_node_count():
			var sub := state.get_node_instance(n)
			if sub != null:
				stack.append(sub)
			for p in state.get_node_property_count(n):
				var value: Variant = state.get_node_property_value(n, p)
				if value is PackedScene:
					stack.append(value as PackedScene)
				else:
					_collect_value(value, into, paths)


const _MODEL_EXTENSIONS: PackedStringArray = ["glb", "gltf", "tscn", "scn", "fbx", "blend", "obj"]


static func _collect_value(value: Variant, into: Array[Resource], paths: PackedStringArray) -> void:
	if value is Mesh:
		var mesh := value as Mesh
		if not into.has(mesh):
			into.append(mesh)
		for i in mesh.get_surface_count():
			_collect_value(mesh.surface_get_material(i), into, paths)
	elif value is Material:
		var material := value as Material
		if not into.has(material):
			into.append(material)
		if material.next_pass != null:
			_collect_value(material.next_pass, into, paths)
	elif value is String:
		var text := value as String
		if text.begins_with("res://") and _MODEL_EXTENSIONS.has(text.get_extension().to_lower()) and not paths.has(text):
			paths.append(text)


## Draws [param items] once now with a [GSRenderWarmup] under the viewport camera, freed when done. Nothing without a camera.
static func draw_now(parent: Node, items: Array[Resource]) -> void:
	var cam := parent.get_viewport().get_camera_3d()
	if cam == null:
		return
	var warm := GSRenderWarmup.new()
	warm.name = "ScenePrewarm"
	warm.add_items(items)
	var free_it := warm.queue_free.unbind(1)
	if not warm.finished.is_connected(free_it):  # a fresh node: runs once per prewarm, never per frame
		var _c := warm.finished.connect(free_it)
	cam.add_child(warm)
	warm.start()

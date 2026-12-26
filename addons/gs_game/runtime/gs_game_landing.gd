extends Node

## The thump of a landing and the strength of the camera kick, for every first-person game: [GSGameClient] adds one in `setup()`. It follows each GameSpice Player Controller `GSFpsController` that enters the tree, plays GameSpice Audio's landing stock chosen by impact (`GSAudioStock.landing_id`) at the body, scaled by `cl_landing_volume`, and sets the controller view's `landing_strength` from `cl_landing_kick`. GameSpice Audio is loaded by path; without it or a `GSAudioManager` in the registry nothing plays. No class_name: the client preloads it.

const CHANNEL := "game.client.landing"
const RULES_SCRIPT := "res://addons/gs_audio/core/gs_audio_landing_rules.gd"
const STOCK_SCRIPT := "res://addons/gs_audio/core/gs_audio_stock.gd"
const AUDIO_SERVICE := &"gs_audio"
const CVAR_KICK := "cl_landing_kick"
const CONTROLLER_CLASS := &"GSFpsController"
const _TreeWatch := preload("res://addons/gs_game/runtime/gs_game_tree_watch.gd")
## What a subclass may replace; one that does filters every added node in script.
const HOOKS: PackedStringArray = ["_on_node_added", "_scan"]

## `GSAudioLandingRules` (volume, minimum impact); built from GameSpice Audio when unset.
var rules: RefCounted = null
## `func() -> Object`: the audio manager (`play_at`); the registry's by default.
var manager_fn: Callable = Callable()
## `func(impact) -> StringName`: the stock id for an impact; GameSpice Audio's `landing_id` by default.
var id_fn: Callable = Callable()
## `func(node) -> bool`: what counts as a controller; unset is [method is_controller].
var controller_fn: Callable = Callable()
## `func() -> Object`: GameSpice Audio's `GSAudioSurfRules`; a landing on a surf ramp is silent when it says so. Unset plays every landing.
var surf_rules_fn: Callable = Callable()
## Multiplier for the camera kick, from [constant CVAR_KICK].
var kick: float = 1.0:
	set(value):
		kick = clampf(value, 0.0, 2.0)
		_apply_kick()

## Landings played, for describe.
var played: int = 0

## The native watch of the tree; null while `node_added` is connected instead.
var _watch: Object = null
var _controllers: Dictionary = {}
var _console_bound: bool = false


## Builds the rules when unset and follows every controller in the tree. False without GameSpice Audio.
func start() -> bool:
	if rules == null:
		if not ResourceLoader.exists(RULES_SCRIPT):
			GSLog.debug(CHANNEL, "gs-audio is not in this build: no landing sounds")
			return false
		var script: Variant = load(RULES_SCRIPT)
		if not (script is GDScript):
			return false
		rules = (script as GDScript).new() as RefCounted
	_setup_tree_watch()
	return true


## Follows the controllers of the tree, those in it now included. A swapped [member controller_fn] is asked of every node, in script.
# native-twin: GSSimTreeWatch.watch
func _setup_tree_watch() -> void:
	if _watch != null or get_tree().node_added.is_connected(_on_node_added):
		_scan(get_tree().root)
		return
	if not controller_fn.is_valid():
		_watch = _TreeWatch.over(self, preload("res://addons/gs_game/runtime/gs_game_landing.gd"), HOOKS, "landing sounds", [], [], [CONTROLLER_CLASS], _on_node_added)
	if _watch != null:
		_watch.call(&"scan", get_tree().root, _on_node_added)
		return
	get_tree().node_added.connect(_on_node_added)
	_scan(get_tree().root)


func _exit_tree() -> void:
	if _watch != null:
		_watch.call(&"stop")
		_watch = null
	var tree := get_tree()
	if tree != null and tree.node_added.is_connected(_on_node_added):
		tree.node_added.disconnect(_on_node_added)


## Registers `cl_landing_volume` and `cl_landing_kick` on a GameSpice Console local source (`add_var`), or on the console's own sources. True when bound.
func bind_console(console: Object) -> bool:
	if console == null or rules == null:
		return false
	var target: Object = console if console.has_method(&"add_var") else null
	if target == null and console.has_method(&"sources"):
		for source: Variant in console.call(&"sources"):
			if source is Object and (source as Object).has_method(&"add_var"):
				target = source
				break
	if target == null:
		return false
	target.call(&"add_var", &"cl_landing_volume", "Landing thump volume: 0 off, 1 stock level",
		func() -> Variant: return rules.get(&"volume"),
		func(v: Variant) -> void: rules.set(&"volume", float(str(v))))
	target.call(&"add_var", StringName(CVAR_KICK), "Camera kick on a landing: 0 none, 1 normal, 2 double",
		func() -> Variant: return kick,
		func(v: Variant) -> void: kick = float(str(v)))
	_console_bound = true
	return true


func _scan(node: Node) -> void:
	_on_node_added(node)
	for child in node.get_children():
		_scan(child)


func _on_node_added(node: Node) -> void:
	if not (controller_fn.call(node) if controller_fn.is_valid() else is_controller(node)):
		return
	if _controllers.has(node.get_instance_id()):
		return
	_controllers[node.get_instance_id()] = weakref(node)
	if node.has_signal(&"landed"):
		node.connect(&"landed", _on_landed.bind(node))
	_apply_kick()


## Whether [param node] is a `GSFpsController` or a subclass, by script, so GameSpice Game names no GameSpice Player Controller class.
static func is_controller(node: Node) -> bool:
	var script: Script = node.get_script() as Script
	while script != null:
		if script.get_global_name() == CONTROLLER_CLASS:
			return true
		script = script.get_base_script()
	return false


func _apply_kick() -> void:
	for id: int in _controllers.keys():
		var controller: Object = (_controllers[id] as WeakRef).get_ref()
		if controller == null or not is_instance_valid(controller):
			var _gone := _controllers.erase(id)
			continue
		var view: Variant = controller.get(&"view")
		if view is Object and "landing_strength" in (view as Object):
			(view as Object).set(&"landing_strength", kick)


func _on_landed(impact: float, controller: Node) -> void:
	if rules == null:
		return
	var scale: float = float(rules.call(&"volume_for", impact))
	if scale <= 0.0:
		return
	if _on_surf_ramp(controller):
		return
	var m: Object = manager_fn.call() if manager_fn.is_valid() else GSRegistry.get_node_service(AUDIO_SERVICE)
	if m == null or not is_instance_valid(m):
		return
	var id: StringName = id_fn.call(impact) if id_fn.is_valid() else _stock_id(impact)
	var body := controller.get_parent() as Node3D
	var at: Vector3 = body.global_position if body != null and body.is_inside_tree() else Vector3.ZERO
	var _handle: Variant = m.call(&"play_at", id, at, scale)
	played += 1


func _on_surf_ramp(controller: Node) -> bool:
	var sr: Object = surf_rules_fn.call() if surf_rules_fn.is_valid() else null
	var body := controller.get_parent() as Node3D
	return sr != null and body != null and bool(sr.get(&"mute_steps")) and bool(sr.call(&"is_surfing", body))


func _stock_id(impact: float) -> StringName:
	if not ResourceLoader.exists(STOCK_SCRIPT):
		return &"landing_medium"
	return (load(STOCK_SCRIPT) as GDScript).call(&"landing_id", impact)


func describe() -> Dictionary:
	return {"followed": _controllers.size(), "played": played, "kick": kick, "console": _console_bound}

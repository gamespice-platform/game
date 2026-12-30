extends Node

## The scrape of a sliding player, for every first-person game: [GSGameClient] adds one in `setup()`. It finds each GameSpice Player Controller `GSFpsController` as it enters the tree, keeps GameSpice Audio's `GSAudioSlide` on those bodies, follows the server's `sv_slide_sounds` and the player's `slide_volume`. GameSpice Audio is loaded by path; without it, or without a `GSAudioManager` in the registry, nothing plays. No class_name: the client preloads it.

const CHANNEL := "game.client.slide"
const SLIDE_SCRIPT := "res://addons/gs_audio/runtime/gs_audio_slide.gd"
const SURF_SCRIPT := "res://addons/gs_audio/runtime/gs_audio_surf.gd"
const SURF_RULES_SCRIPT := "res://addons/gs_audio/core/gs_audio_surf_rules.gd"
const DEF_SCRIPT := "res://addons/gs_settings/core/gs_settings_def.gd"
const SCHEMA_SCRIPT := "res://addons/gs_settings/core/gs_settings_schema.gd"
const STOCK_SCRIPT := "res://addons/gs_menu/stock/gs_menu_stock.gd"
const CVAR := "sv_slide_sounds"
const SETTING := &"slide_volume"
const CONTROLLER_CLASS := &"GSFpsController"
const _TreeWatch := preload("res://addons/gs_game/runtime/gs_game_tree_watch.gd")
## What a subclass may replace; one that does filters every added node in script.
const HOOKS: PackedStringArray = ["_on_node_added", "_scan"]

## The slide node (GameSpice Audio's `GSAudioSlide`, or a stand-in); built by [method start] when unset.
var slide: Node = null
## `func() -> Object`: the game link whose replicated cvars to follow; null offline.
var link_fn: Callable = Callable()
## `func() -> Object`: a settings manager (`changed` signal, `get_float`) holding [constant SETTING].
var settings_fn: Callable = Callable()
## `func(node) -> bool`: what counts as a controller; unset is [method is_controller]. A suite swaps it.
var controller_fn: Callable = Callable()
## GameSpice Audio's `GSAudioSurf` (the glide on a ramp), built by [method start] when GameSpice Audio ships it.
var surf: Node = null
## The `GSAudioSurfRules` behind [member surf] and its replicated `sv_surf_*` cvars; shared with [GSGameLanding] to mute landings.
var surf_rules: RefCounted = null
## Specs read once when the rules are built, so the per-frame bind never loads.
var _surf_specs: Array = []
## The server's switch, from [constant CVAR].
var enabled: bool = true

## The native watch of the tree; null while `node_added` is connected instead.
var _watch: Object = null
var _controllers: Dictionary[int, WeakRef] = {}
var _bound_link: Object = null
var _bound_settings: Object = null
var _frame: RefCounted = GSNativeHooks.make(&"GSSimGameFrame", "slides make no sound")


## The server cvar's name, value, description and flags, for the module that binds it.
static func cvar_spec() -> Dictionary:
	return {
		"name": CVAR, "value": "1",
		"description": "Whether sliding scrapes the ground audibly (1) or is silent (0)",
	}


## Adds [constant SETTING] to a `GSSettingsSchema` that lacks it. Null is a no-op.
static func declare(schema: Object) -> void:
	if schema == null or schema.call(&"has", SETTING):
		return
	var def_script: Variant = load(DEF_SCRIPT) if ResourceLoader.exists(DEF_SCRIPT) else null
	if not (def_script is GDScript):
		return
	var def: Object = (def_script as GDScript).call(&"number", SETTING, 1.0, 0.0, 1.0, &"audio")
	if def != null and def.has_method(&"with_description"):
		def = def.call(&"with_description", "How loud sliding scrapes the ground.")
	var _added: Variant = schema.call(&"add", def)


## Declares [constant SETTING] on a GameSpice Menu settings node's schema before its `setup()`, building the stock schema first when the node has none.
static func declare_on(menu_settings: Object) -> void:
	if menu_settings == null or not ("schema" in menu_settings):
		return
	var schema: Object = menu_settings.get(&"schema")
	if schema == null:
		if not ResourceLoader.exists(SCHEMA_SCRIPT) or not ResourceLoader.exists(STOCK_SCRIPT):
			return
		schema = (load(SCHEMA_SCRIPT) as GDScript).new()
		var _stock: Variant = (load(STOCK_SCRIPT) as GDScript).call(&"declare", schema)
		menu_settings.set(&"schema", schema)
	declare(schema)


## Builds the slide node when unset and starts following every controller in the tree. False (and a debug line) without GameSpice Audio.
func start() -> bool:
	if slide == null:
		if not ResourceLoader.exists(SLIDE_SCRIPT):
			GSLog.debug(CHANNEL, "gs-audio is not in this build: no slide sounds")
			return false
		var script: Variant = load(SLIDE_SCRIPT)
		if not (script is GDScript):
			return false
		slide = (script as GDScript).new() as Node
		slide.name = "Slide"
	if slide.get_parent() == null:
		add_child(slide)
	_start_surf()
	_setup_tree_watch()
	return true


## Follows the controllers of the tree, those in it now included. A swapped [member controller_fn] is asked of every node, in script.
# native-twin: GSSimTreeWatch.watch
func _setup_tree_watch() -> void:
	if _watch != null or get_tree().node_added.is_connected(_on_node_added):
		_scan(get_tree().root)
		return
	if not controller_fn.is_valid():
		_watch = _TreeWatch.over(self, preload("res://addons/gs_game/runtime/gs_game_slide_sounds.gd"), HOOKS, "slide sounds", [], [], [CONTROLLER_CLASS], _on_node_added)
	if _watch != null:
		_watch.call(&"scan", get_tree().root, _on_node_added)
		return
	get_tree().node_added.connect(_on_node_added)
	_scan(get_tree().root)


func _start_surf() -> void:
	if surf != null or not ResourceLoader.exists(SURF_SCRIPT) or not ResourceLoader.exists(SURF_RULES_SCRIPT):
		return
	var node: Variant = load(SURF_SCRIPT).new()
	if not (node is Node):
		return
	surf = node as Node
	surf.name = "Surf"
	surf_rules = load(SURF_RULES_SCRIPT).new() as RefCounted
	_surf_specs = surf_cvar_specs()
	surf.set(&"rules", surf_rules)
	add_child(surf)


## The `sv_surf_*` cvar specs (name, value, description, range) of GameSpice Audio, or none without it.
static func surf_cvar_specs() -> Array:
	if not ResourceLoader.exists(SURF_RULES_SCRIPT):
		return []
	return (load(SURF_RULES_SCRIPT) as GDScript).call(&"cvar_specs")


func _exit_tree() -> void:
	if _watch != null:
		_watch.call(&"stop")
		_watch = null
	var tree := get_tree()
	if tree != null and tree.node_added.is_connected(_on_node_added):
		tree.node_added.disconnect(_on_node_added)


func _scan(node: Node) -> void:
	_on_node_added(node)
	for child in node.get_children():
		_scan(child)


func _on_node_added(node: Node) -> void:
	if (controller_fn.call(node) if controller_fn.is_valid() else is_controller(node)):
		_controllers[node.get_instance_id()] = weakref(node)
		_followed_dirty = true
		if not node.tree_exiting.is_connected(_on_controller_leaving):
			node.tree_exiting.connect(_on_controller_leaving, CONNECT_ONE_SHOT)


## Whether [param node] is a `GSFpsController` or a subclass of one, by script, so GameSpice Game names no GameSpice Player Controller class.
static func is_controller(node: Node) -> bool:
	var script: Script = node.get_script() as Script
	while script != null:
		if script.get_global_name() == CONTROLLER_CLASS:
			return true
		script = script.get_base_script()
	return false


var _bodies: Array[Node3D] = []
## Whether the followed set may have changed since the last keep pass: a controller entered or is leaving the tree.
## Clear (and the slide and surf nodes the same), the frame skips the controller walk and the two keeps.
var _followed_dirty := true
var _kept_slide: Node = null
var _kept_surf: Node = null


func _on_controller_leaving() -> void:
	_followed_dirty = true


## The bodies being followed, one per live controller; the array is reused each call.
func bodies() -> Array[Node3D]:
	var out := _bodies
	out.clear()
	for id: int in _controllers.keys():
		var controller: Node = (_controllers[id] as WeakRef).get_ref()
		if controller == null or not is_instance_valid(controller) or not controller.is_inside_tree():
			if controller == null or not is_instance_valid(controller):
				var _gone := _controllers.erase(id)
			continue
		var body := controller.get_parent() as Node3D
		if body != null:
			out.append(body)
	return out


## Followed body to its controller's movement state, resolved once per change of the followed set and held so a direct callable to one stays valid.
## Untyped on purpose: a player who leaves is a freed key, and a typed dictionary's loop stops at one with an engine error.
var _states: Dictionary = {}
var _spare_states: Dictionary = {}


func _sliding(body: Node3D) -> bool:
	var state: Object = _states.get(body)
	return state != null and bool(state.call(&"is_sliding"))  # perf-lint: allow dynamic_call GSFpsState is not named here


## The state behind [param body]'s first controller, or null when it cannot say whether it slides.
func _state_of(body: Node3D) -> Object:
	for child in body.get_children():
		if _controllers.has(child.get_instance_id()):
			var state: Object = child.get(&"state") as Object  # perf-lint: allow dynamic_call only when the followed set changes
			return state if state != null and state.has_method(&"is_sliding") else null  # perf-lint: allow dynamic_call the same
	return null


## Resolves the bodies again on the next frame: for a host that gives a controller another `state` after it entered the tree.
func refresh() -> void:
	_followed_dirty = true


## Hands each body's own `is_sliding` to the slide node, so the per-tick question is one call and no child walk. A body
## already followed with another state is followed anew. The old states stay held until the new callables are in place.
func _bind_states(followed: Array[Node3D]) -> void:
	var states := _spare_states
	states.clear()
	var direct := slide.has_method(&"track") and slide.has_method(&"untrack")
	for body: Node3D in followed:
		var state := _state_of(body)
		if state == null:
			continue
		states[body] = state
		if not direct:
			continue
		if _states.get(body) != state:
			slide.call(&"untrack", body)  # perf-lint: allow dynamic_call only when the followed set changes
		slide.call(&"track", body, Callable(state, &"is_sliding"))  # perf-lint: allow dynamic_call the same
	if direct:
		for body: Variant in _states:
			if is_instance_valid(body) and not states.has(body):
				slide.call(&"untrack", body)  # perf-lint: allow dynamic_call the same
	_spare_states = _states
	_states = states


# native-twin: GSSimGameFrame.slides
func _process(_delta: float) -> void:
	if _frame != null:
		_frame.slides(self)


## Called after a controller entered or left the tree, never every frame.
# hot-script: rules when a controller came or went, never per frame
func _keep_followed() -> void:
	_followed_dirty = false
	_kept_slide = slide
	_kept_surf = surf
	var followed := bodies()
	_bind_states(followed)
	slide.call(&"keep", followed, _sliding)  # perf-lint: allow dynamic_call when a controller came or went
	if surf != null:
		surf.call(&"keep_surfers", followed)  # perf-lint: allow dynamic_call when a controller came or went


## [member link_fn] answered another link.
func _bind_link(l: Object) -> void:
	_bound_link = l
	if l.has_method(&"replicated_cvar") and l.has_signal(&"replicated_cvar_changed"):
		var held := String(l.call(&"replicated_cvar", CVAR, ""))
		if held != "":
			enabled = held != "0"
		if surf_rules != null:
			for spec: Dictionary in _surf_specs:
				var v := String(l.call(&"replicated_cvar", String(spec["name"]), ""))
				if v != "":
					surf_rules.call(&"apply_cvar", String(spec["name"]), v)
		if not l.is_connected(&"replicated_cvar_changed", _on_cvar):
			l.connect(&"replicated_cvar_changed", _on_cvar)


## [member settings_fn] answered another settings node.
func _bind_settings(s: Object) -> void:
	_bound_settings = s
	if s.has_signal(&"changed"):
		if not s.is_connected(&"changed", _on_setting):
			s.connect(&"changed", _on_setting)
	if s.has_method(&"get_float"):
		slide.set(&"volume", float(s.call(&"get_float", SETTING, 1.0)))


func _on_cvar(cvar_name: String, value: String) -> void:
	if cvar_name == CVAR:
		enabled = value != "0"
	elif surf_rules != null and cvar_name.begins_with("sv_surf_"):
		surf_rules.call(&"apply_cvar", cvar_name, value)


func _on_setting(key: StringName, value: Variant, _why: StringName) -> void:
	if key == SETTING and slide != null:
		slide.set(&"volume", float(value))

class_name GSGameMapEditMode
extends Node

## The in-game map editor as a mode of a game: one key (InputMap action [constant TOGGLE_ACTION], F9 unless something bound it) opens one window (gs_game_map_edit_shell.gd) with a tab per kind of object: gs-workbench's spawns, weapons and zones, the converted map's own objects, and what other addons register with [method register_provider]. The same key closes it. Everything the point tabs write goes through [member workbench]'s api, so the workbench's permit, rate limit and save apply: solo and listen hosts write as the local actor, a connected admin as the remote client (and the server checks it again). The game hands over a camera, a physics ray, the map id and the points shown; after an edit it applies them to the running match. Use: `add_child`, set the callables, `workbench` and `world`.

const EDITOR_SCRIPT := "res://addons/gs_workbench/gs_workbench_spawn_editor.gd"
const TOGGLE_ACTION := &"gs_map_edit_toggle"
## Shift+F9 by default: the world-doc editor (the converted map's spawns, control points, regen volumes and entities, exported as an edits file).
const WORLD_TOGGLE_ACTION := &"gs_map_world_edit_toggle"
const WorldEditor := preload("gs_game_map_edit_world.gd")
const WorldPanel := preload("gs_game_map_edit_world_panel.gd")
## What another addon extends to put its objects (timer zones, props) in this editor.
const Provider := preload("gs_game_map_edit_provider.gd")
const DuckProvider := preload("gs_game_map_edit_duck.gd")
const Shell := preload("gs_game_map_edit_shell.gd")
const Points := preload("gs_game_map_edit_points.gd")
const WorldProvider := preload("gs_game_map_edit_world_provider.gd")
const PropsProvider := preload("gs_game_map_edit_props.gd")
const WORLD_TAB := "world"
## How long the "unsaved changes" warning waits for the second press that discards them.
const DISCARD_MS := 6000
const CHANNEL := "game.mapedit"

## The editor window opened or closed.
signal active_changed(on: bool)
## A toggle key was pressed but the editor refused (no permission, no map). [param reason] is player-readable.
signal refused(reason: String)
## A point was written (its id); the game applies the new points to the running match here.
signal edited(id: String)
## The world-doc editor wrote its edits file (the path).
signal world_exported(path: String)
## A provider was registered or removed.
signal providers_changed

@export var toggle_action: StringName = TOGGLE_ACTION
@export var world_toggle_action: StringName = WORLD_TOGGLE_ACTION
var workbench: GSGameWorkbench = null
## The node the gizmos live under (a Node3D of the world).
var world: Node = null
## Callable() -> Node: the world when it changes between maps; read at each start, over [member world].
var world_fn: Callable = Callable()
## Callable() -> Camera3D the player looks through.
var camera_fn: Callable = Callable()
## Callable() -> Camera2D: a 2D game's camera. Used when [member camera_fn] is unset; the markers then live on [GSGameMapEditPlane] and [member ray_fn] is the plane's own.
var camera2d_fn: Callable = Callable()
## Callable(from: Vector3, dir: Vector3) -> {position, normal} or {}: the game's physics ray.
var ray_fn: Callable = Callable()
## Callable() -> String: the running map's id (the `spawn` profile id).
var map_id_fn: Callable = Callable()
## Callable() -> Array of {id, pos, yaw, team, enabled, weight, tags, kind}: the map's points with overrides applied.
var shown_fn: Callable = Callable()
## Callable() -> bool: the player is typing in a box; the key is ignored.
var typing_fn: Callable = Callable()
## Callable() -> Array of {id, pos, yaw, weapon, respawn_sec, enabled}: the map's weapon points. Empty (unset) keeps the editor on player spawns.
var weapon_shown_fn: Callable = Callable()
## The weapon ids W lets the editor place.
var weapon_ids: Array = []
## Callable() -> Array of {id, pos, yaw, zone, size, enabled}: the map's zones. Empty (unset) keeps zones off.
var zone_shown_fn: Callable = Callable()
## The zone names Z lets the editor place.
var zone_ids: Array = []
## How many teams the mode plays.
var team_count := 2
## Callable() -> String: the running map's world json (`worlds/<id>/<id>.json` of its maps pack), "" when it has none. Unset keeps the world editor off.
var world_doc_fn: Callable = Callable()
## Callable() -> bool: whether the world editor may open; unset asks [method may_edit] (the workbench permission).
var world_permit_fn: Callable = Callable()
## Callable(p: Vector3) -> Vector3: the nearest navigation point, for the check's off-nav rule; unset skips that rule.
var world_nav_fn: Callable = Callable()
## The mode tags keys 1..9 toggle on a spawn; empty keeps the editor's own list (ffa, tdm, gungame, cp).
var world_mode_tags: PackedStringArray = []
## Entity classes the world editor places; empty keeps its own list.
var world_entity_classes: PackedStringArray = []
## The registered providers (gs_game_map_edit_provider.gd), in tab order; change it through [method register_provider].
var providers: Array[RefCounted] = []
var editor: Node3D = null
## The open world-doc editor (gs_game_map_edit_world.gd), or null.
var world_editor: Node3D = null
var world_panel: Control = null
## The open editor window, or null.
var shell: Shell = null
var _world_layer: CanvasLayer = null
var _plane: GSGameMapEditPlane = null
var _layer: CanvasLayer = null
var _warned_at := -DISCARD_MS


## Puts the toggle on the Controls page: a "Map editor" row on [param bindings] (a GSMenuBindings, duck-typed so this addon needs no gs-menu), on F9 or the next free key. A game's own row for the action is kept.
static func add_binding(bindings: Object) -> void:
	if bindings == null or not bindings.has_method(&"add") or not bindings.has_method(&"row_for_action"):
		return
	if not (bindings.call(&"row_for_action", TOGGLE_ACTION) as Dictionary).is_empty():
		return
	var key := "F9"
	if bindings.has_method(&"free_key"):
		key = str(bindings.call(&"free_key", ["F9", "F10", "F11"]))
	var group := str(bindings.call(&"help_group")) if bindings.has_method(&"help_group") else "General"
	bindings.call(&"add", TOGGLE_ACTION, &"bind_map_edit", "Map editor", key, group)


## Gives [constant TOGGLE_ACTION] F9 unless something (a bindings page) already registered it.
static func ensure_action(action: StringName = TOGGLE_ACTION) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_F9
	InputMap.action_add_event(action, key)


## Gives [constant WORLD_TOGGLE_ACTION] Shift+F9 unless something already registered it.
static func ensure_world_action(action: StringName = WORLD_TOGGLE_ACTION) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_F9
	key.shift_pressed = true
	InputMap.action_add_event(action, key)


static func available() -> bool:
	return ResourceLoader.exists(EDITOR_SCRIPT)


## Whether the world-doc editor can run in this build (GameSpice Spawn's edit scripts are present).
static func world_available() -> bool:
	return WorldEditor.available()


## Puts another addon's objects in the editor: [param provider] extends gs_game_map_edit_provider.gd, or has its methods (at least `id` and `rows`; gs_game_map_edit_duck.gd wraps it, and that wrapper is what [method find_provider] returns). False (and a log line) when its id is empty or taken. It may be registered at any time, before or while the editor is open.
func register_provider(provider: RefCounted) -> bool:
	if not (provider is Provider) and DuckProvider.fits(provider):
		provider = DuckProvider.new(provider)
	if not (provider is Provider) or (provider as Provider).id().is_empty() or find_provider((provider as Provider).id()) != null:
		GSLog.warn(CHANNEL, "map edit provider not registered: it needs a provider's methods and a free id")
		return false
	providers.append(provider)
	if shell != null and (provider as Provider).refuse_reason().is_empty():
		shell.model.add(provider as Provider, _context())
	providers_changed.emit()
	return true


func unregister_provider(provider_id: String) -> bool:
	var found := find_provider(provider_id)
	if found == null:
		return false
	providers.erase(found)
	if shell != null:
		shell.model.drop(found as Provider)
		_show_what_is_left()
	providers_changed.emit()
	return true


func find_provider(provider_id: String) -> RefCounted:
	for p in providers:
		if (p as Provider).id() == provider_id:
			return p
	return null


func _ready() -> void:
	add_to_group(&"gs_map_edit")
	ensure_action(toggle_action)
	ensure_world_action(world_toggle_action)
	if find_provider(PropsProvider.PROPS) == null:
		var _ok := register_provider(PropsProvider.new(may_edit, _map_id))
	# An addon that was here first offers its provider now (GameSpice Timer's zones).
	get_tree().call_group(&"gs_map_edit_source", &"offer_to_map_editor", self)


func _map_id() -> String:
	return str(map_id_fn.call()) if map_id_fn.is_valid() else ""


## The actor the edits are made as: the connected admin's remote identity, else the local one.
func actor() -> Variant:
	if workbench != null and workbench.remote_client != null:
		return GSGameWorkbenchRemoteClient.ACTOR
	return GSGameWorkbench.LOCAL_ACTOR


## Whether [method actor] may write spawn points now (the edit and the save flag of the runtime).
func may_edit() -> bool:
	if workbench == null or workbench.api == null:
		return false
	var rt: Variant = workbench.api.get("runtime")
	var who: Variant = actor()
	return workbench.api.permits(who, str(rt.get("edit_flag"))) and workbench.api.permits(who, str(rt.get("save_flag")))


## Why the player cannot open the editor now, in words a player can read; empty when they can. The pause menu's Server page shows it under a disabled button.
func refuse_reason() -> String:
	if not _allowed_providers().is_empty():
		return ""
	if not available():
		return "The map editor is not in this build."
	if workbench == null or workbench.api == null:
		return "The map editor needs the workbench, which is not running here."
	if may_edit():
		return ""
	if workbench.remote_client != null:
		return "Map editing needs an admin account on this server."
	return "Map editing needs the workbench permission."


## Whether the editor is open with the game's points, or with only other addons' objects.
func is_active() -> bool:
	return editor != null or (shell != null and world_editor == null)


## Whether the window is open, on any tab.
func is_open() -> bool:
	return shell != null


## In [method Node._input] so a menu or pointer-capture layer cannot swallow the key.
func _input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var world_key := event.is_action_pressed(world_toggle_action, false, true)
	if not world_key and not event.is_action_pressed(toggle_action, false, true):
		return
	if typing_fn.is_valid() and bool(typing_fn.call()):
		return
	if GSGameWorkbench.text_has_focus(get_viewport().gui_get_focus_owner()):
		return
	var res: GSResult = toggle_world() if world_key else toggle()
	if res != null and not res.ok:
		var why := str(res.error.message) if res.error != null else "refused"
		GSLog.warn(CHANNEL, "map editor key refused", {"reason": why})
		refused.emit(why)
	get_viewport().set_input_as_handled()


func toggle() -> GSResult:
	return close() if is_open() else start()


## Closes the window and every tab. With unsaved changes the first call only says so; a second within a few seconds discards them.
func close() -> GSResult:
	if shell == null:
		return GSResult.success(false)
	if shell.model.any_dirty() and Time.get_ticks_msec() - _warned_at > DISCARD_MS:
		_warned_at = Time.get_ticks_msec()
		shell.say("Unsaved changes: Ctrl+S saves them, closing again discards them")
		return GSResult.success(false)
	stop_world()
	stop()
	_close_shell()
	return GSResult.success(true)


## Opens the editor on the game's points, or on the registered providers when the points cannot be edited here. Fails (and changes nothing) without the addon, a world, a camera, a map or the permission.
func start() -> GSResult:
	if editor != null:
		shell.model.open_tab(Points.SPAWNS)
		return GSResult.success(true)
	var res := _start_points()
	if res.ok or shell != null or _allowed_providers().is_empty():
		return res
	var cam: Camera3D = camera_fn.call() if camera_fn.is_valid() else null
	var map_id := str(map_id_fn.call()) if map_id_fn.is_valid() else ""
	if cam == null or map_id.is_empty() or world == null:
		return res
	_open_shell(cam, ray_fn, map_id, false)
	_show_what_is_left()
	return GSResult.success(true)


func _start_points() -> GSResult:
	if world_fn.is_valid():
		world = world_fn.call() as Node
	if not available():
		return GSResult.fail(GSError.CODE_STATE, "gs-workbench is not in this build")
	var flat := not camera_fn.is_valid() and camera2d_fn.is_valid()
	if workbench == null or workbench.api == null or (world == null and not flat) or not (camera_fn.is_valid() or flat) or not map_id_fn.is_valid():
		return GSResult.fail(GSError.CODE_STATE, "the map editor is not wired")
	if not may_edit():
		GSLog.info(CHANNEL, "map editor refused: no permission", {"actor": str(actor())})
		return GSResult.fail(GSError.CODE_FORBIDDEN, "map editing needs the workbench permission")
	var map_id := str(map_id_fn.call())
	var cam: Camera3D = null if flat else camera_fn.call()
	if (cam == null and not flat) or map_id.is_empty():
		return GSResult.fail(GSError.CODE_STATE, "no camera or map to edit")
	var edit_ray := ray_fn
	if flat:
		_plane = GSGameMapEditPlane.new()
		_plane.camera2d_fn = camera2d_fn
		add_child(_plane)
		cam = _plane.camera
		world = _plane.content
		edit_ray = Callable(GSGameMapEditPlane, "ray")
	_build_editor(cam, edit_ray, map_id, flat)
	_open_shell(cam, edit_ray, map_id, flat)
	shell.model.add(Points.new(editor, Points.SPAWNS), _context())
	if weapon_shown_fn.is_valid():
		shell.model.add(Points.new(editor, Points.WEAPONS), _context())
	if zone_shown_fn.is_valid() and not _replaced(Points.ZONES):
		shell.model.add(Points.new(editor, Points.ZONES), _context())
	shell.model.open_tab(Points.SPAWNS)
	GSLog.info(CHANNEL, "map editor on", {"map": map_id, "actor": str(actor())})
	return GSResult.success(true)


func _build_editor(cam: Camera3D, edit_ray: Callable, map_id: String, flat: bool) -> void:
	var script: GDScript = load(EDITOR_SCRIPT)
	editor = script.new()
	editor.name = "MapEditSpawns"
	editor.set("api", workbench.api)
	editor.set("actor", actor())
	editor.set("map_id", map_id)
	editor.set("camera", cam)
	editor.set("ray_fn", edit_ray)
	editor.set("team_count", team_count)
	editor.set("aim_centre", not flat)
	if weapon_shown_fn.is_valid():
		editor.set("weapon_ids", weapon_ids)
	if zone_shown_fn.is_valid():
		editor.set("zone_ids", zone_ids)
	# An older gs-workbench's spawn editor has no kind switch: connecting would be an engine error on every F9.
	if (weapon_shown_fn.is_valid() or zone_shown_fn.is_valid()) and editor.has_signal(&"profile_kind_changed"):
		editor.connect("profile_kind_changed", _on_kind_changed)
	world.add_child(editor)
	# The window reads the mouse and the keys; the editor under it only stores and draws.
	editor.set_process_unhandled_input(false)
	if _plane != null:
		_plane.gizmo_host = editor
	editor.call("load_points", shown_fn.call() if shown_fn.is_valid() else [])
	editor.connect("changed", _on_changed)


# --- the window ---

func _context() -> Dictionary:
	return {"camera": shell.camera, "ray_fn": shell.ray_fn, "map_id": shell.map_id, "world": world}


## The registered providers this player may use here.
func _allowed_providers() -> Array[Provider]:
	var out: Array[Provider] = []
	for p in providers:
		if (p as Provider).refuse_reason().is_empty():
			out.append(p as Provider)
	return out


## Whether a registered provider covers the editor's own tab [param tab_id] (a game's zones tool instead of the point zones).
func _replaced(tab_id: String) -> bool:
	for p in _allowed_providers():
		if p.has_method(&"replaces") and tab_id in p.call(&"replaces"):
			return true
	return false


func _open_shell(cam: Camera3D, edit_ray: Callable, map_id: String, flat: bool) -> void:
	if shell != null:
		return
	# F9 with the pause menu open left the menu over the editor and the mouse captured.
	if is_inside_tree():
		get_tree().call_group(&"gs_menu", &"close_all")
	shell = Shell.new()
	shell.camera = cam
	shell.ray_fn = edit_ray
	shell.map_id = map_id
	shell.frees_pointer = not flat
	shell.model.flat = flat
	if flat:
		shell.model.grid = 8.0
	if editor == null and may_edit() and available():
		shell.model.offers.append({"id": Points.SPAWNS, "title": "Spawns"})
	if _may_open_world().ok:
		shell.model.offers.append({"id": WORLD_TAB, "title": "World"})
	_layer = CanvasLayer.new()
	_layer.layer = 120
	_layer.add_child(shell)
	add_child(_layer)
	shell.model.tab_wanted.connect(_on_tab_wanted)
	shell.close_wanted.connect(close)
	shell.details_wanted.connect(_on_details_wanted)
	for p in _allowed_providers():
		shell.model.add(p, _context())
	if not world.tree_exiting.is_connected(_on_world_gone):
		world.tree_exiting.connect(_on_world_gone)
	active_changed.emit(true)


func _close_shell() -> void:
	if shell == null:
		return
	for p: Provider in shell.model.providers.duplicate():
		shell.model.drop(p)
	if is_instance_valid(world) and world.tree_exiting.is_connected(_on_world_gone):
		world.tree_exiting.disconnect(_on_world_gone)
	shell = null
	_layer.queue_free()
	_layer = null
	_warned_at = -DISCARD_MS
	active_changed.emit(false)


## After a tab went away: opens another one that is loaded, or closes the window when none is.
func _show_what_is_left() -> void:
	if shell == null or shell.model.active != null:
		return
	if shell.model.providers.is_empty():
		_close_shell()
	else:
		shell.model.open_tab(shell.model.providers[0].id())


func _on_tab_wanted(tab_id: String) -> void:
	var res := start_world() if tab_id == WORLD_TAB else start()
	if not res.ok:
		shell.say(str(res.error.message))


func _on_details_wanted(on: bool) -> void:
	if world_panel != null:
		world_panel.visible = on


## The map changed under the open editor: its objects are gone, so there is nothing left to save into.
func _on_world_gone() -> void:
	_drop_all.call_deferred()


func _drop_all() -> void:
	stop_world()
	stop()
	_close_shell()


## Puts the game's points away; the window stays while another tab is loaded.
func stop() -> GSResult:
	if editor == null:
		return GSResult.success(false)
	_drop_tabs([Points.SPAWNS, Points.WEAPONS, Points.ZONES])
	if is_instance_valid(editor):
		editor.queue_free()
	editor = null
	if _plane != null:
		_plane.queue_free()
		_plane = null
	_show_what_is_left()
	return GSResult.success(true)


func _drop_tabs(ids: Array[String]) -> void:
	for tab_id in ids:
		var found := shell.model.find(tab_id) if shell != null else null
		if found != null:
			shell.model.drop(found)


## Reloads the gizmos from [member shown_fn] (the match's points changed under the editor).
func refresh() -> void:
	if editor == null:
		return
	var fn := shown_fn
	match str(editor.get("profile_kind")):
		"weapon_spawn":
			fn = weapon_shown_fn
		"map_zone":
			fn = zone_shown_fn
	if fn.is_valid():
		editor.call("load_points", fn.call())


func _on_kind_changed(_kind: String) -> void:
	refresh()


func _on_changed(id: String) -> void:
	edited.emit(id)


func is_world_active() -> bool:
	return world_editor != null


## Shift+F9: opens the editor on the World tab, goes to it, or closes the editor when it is showing.
func toggle_world() -> GSResult:
	if is_world_active() and shell.model.active == shell.model.find(WORLD_TAB):
		return close()
	return start_world()


func _may_open_world() -> GSResult:
	if not world_available():
		return GSResult.fail(GSError.CODE_STATE, "gs-spawn is not in this build")
	if world == null or not camera_fn.is_valid() or not world_doc_fn.is_valid():
		return GSResult.fail(GSError.CODE_STATE, "the world editor is not wired")
	var permitted := bool(world_permit_fn.call()) if world_permit_fn.is_valid() else may_edit()
	if not permitted:
		return GSResult.fail(GSError.CODE_FORBIDDEN, "world editing needs the workbench permission")
	if str(world_doc_fn.call()).is_empty():
		return GSResult.fail(GSError.CODE_STATE, "no camera or world json to edit")
	return GSResult.success(true)


## Opens the world-doc editor on [member world_doc_fn]'s json as the window's World tab. Fails (and changes nothing) without GameSpice Spawn, a world, a camera, a world json or the permission; a world json that does not load (or whose edits file does not apply) fails with the reason.
func start_world() -> GSResult:
	if is_world_active():
		shell.model.open_tab(WORLD_TAB)
		return GSResult.success(true)
	if world_fn.is_valid():
		world = world_fn.call() as Node
	var may := _may_open_world()
	if not may.ok:
		GSLog.info(CHANNEL, "world editor refused", {"actor": str(actor()), "reason": str(may.error.message)})
		return may
	var path := str(world_doc_fn.call())
	var cam: Camera3D = camera_fn.call()
	if cam == null:
		return GSResult.fail(GSError.CODE_STATE, "no camera or world json to edit")
	var ed := WorldEditor.new()
	ed.name = "MapEditWorld"
	ed.camera = cam
	ed.ray_fn = ray_fn
	ed.typing_fn = typing_fn
	ed.nav_fn = world_nav_fn
	if not world_mode_tags.is_empty():
		ed.mode_tags = world_mode_tags
	if not world_entity_classes.is_empty():
		ed.entity_classes = world_entity_classes
	world.add_child(ed)
	var map_id := str(map_id_fn.call()) if map_id_fn.is_valid() else ""
	var err: String = ed.open(path, map_id)
	if not err.is_empty():
		ed.queue_free()
		GSLog.warn(CHANNEL, "world editor did not open", {"path": path, "error": err})
		return GSResult.fail(GSError.CODE_STATE, err)
	world_editor = ed
	ed.set_process_unhandled_input(false)
	ed.exported.connect(_on_world_exported)
	_open_shell(cam, ray_fn, map_id, false)
	_world_layer = CanvasLayer.new()
	_world_layer.layer = 121
	var panel := WorldPanel.new()
	world_panel = panel
	panel.visible = false
	_world_layer.add_child(panel)
	add_child(_world_layer)
	panel.attach(ed)
	panel.offset_left -= shell.right_inset()
	panel.offset_right -= shell.right_inset()
	panel.offset_top += shell.top_inset()
	shell.model.add(WorldProvider.new(ed), _context())
	shell.model.open_tab(WORLD_TAB)
	GSLog.info(CHANNEL, "world editor on", {"path": path, "actor": str(actor())})
	return GSResult.success(true)


## Puts the World tab away without saving it; the window stays while another tab is loaded.
func stop_world() -> GSResult:
	if world_editor == null:
		return GSResult.success(false)
	_drop_tabs([WORLD_TAB])
	if is_instance_valid(world_editor):
		world_editor.queue_free()
	world_editor = null
	world_panel = null
	_world_layer.queue_free()
	_world_layer = null
	_show_what_is_left()
	return GSResult.success(true)


func _on_world_exported(path: String) -> void:
	GSLog.info(CHANNEL, "world edits exported", {"path": path})
	world_exported.emit(path)

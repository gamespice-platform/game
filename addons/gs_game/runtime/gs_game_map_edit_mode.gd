class_name GSGameMapEditMode
extends Node

## The in-game map editor as a mode of a game: one key (InputMap action [constant TOGGLE_ACTION], F9 unless something bound it) adds gs-workbench's spawn editor under the world, aimed from the crosshair, and the same key removes it. Everything it writes goes through [member workbench]'s api, so the workbench's permit, rate limit and save apply: solo and listen hosts write as the local actor, a connected admin as the remote client (and the server checks it again). The game hands over a camera, a physics ray, the map id and the points shown; after an edit it applies them to the running match. Use: `add_child`, set the callables, `workbench` and `world`.

const EDITOR_SCRIPT := "res://addons/gs_workbench/gs_workbench_spawn_editor.gd"
const TOGGLE_ACTION := &"gs_map_edit_toggle"
## Shift+F9 by default: the world-doc editor (the converted map's spawns, control points, regen volumes and entities, exported as an edits file).
const WORLD_TOGGLE_ACTION := &"gs_map_world_edit_toggle"
const WorldEditor := preload("gs_game_map_edit_world.gd")
const WorldPanel := preload("gs_game_map_edit_world_panel.gd")
const CHANNEL := "game.mapedit"
const HELP := "MAP EDIT  click: place / select   0..8: team (0 random)   F: flag stand   W: weapon spawns   Z: zones ([ ] pick, - = size)   Q/E turn   T team   V enable   [ ] weight   M move   Del remove   Ctrl+Z / Ctrl+Y undo / redo"

signal active_changed(on: bool)
## A toggle key was pressed but the editor refused (no permission, no map). [param reason] is player-readable.
signal refused(reason: String)
## A point was written (its id); the game applies the new points to the running match here.
signal edited(id: String)
## The world-doc editor wrote its edits file (the path).
signal world_exported(path: String)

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
var editor: Node3D = null
## The open world-doc editor (gs_game_map_edit_world.gd), or null.
var world_editor: Node3D = null
var world_panel: Control = null
var _world_layer: CanvasLayer = null
var _plane: GSGameMapEditPlane = null
var _help: Label = null
var _layer: CanvasLayer = null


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


func _ready() -> void:
	add_to_group(&"gs_map_edit")
	ensure_action(toggle_action)
	ensure_world_action(world_toggle_action)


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
	if not available():
		return "The map editor is not in this build."
	if workbench == null or workbench.api == null:
		return "The map editor needs the workbench, which is not running here."
	if may_edit():
		return ""
	if workbench.remote_client != null:
		return "Map editing needs an admin account on this server."
	return "Map editing needs the workbench permission."


func is_active() -> bool:
	return editor != null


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
	return stop() if is_active() else start()


## Opens the editor. Fails (and changes nothing) without the addon, a world, a camera, a map or the permission.
func start() -> GSResult:
	if is_active():
		return GSResult.success(true)
	stop_world()
	if not available():
		return GSResult.fail(GSError.CODE_STATE, "gs-workbench is not in this build")
	if world_fn.is_valid():
		world = world_fn.call() as Node
	var flat := not camera_fn.is_valid() and camera2d_fn.is_valid()
	if workbench == null or workbench.api == null or (world == null and not flat) or not (camera_fn.is_valid() or flat) or not map_id_fn.is_valid():
		return GSResult.fail(GSError.CODE_STATE, "the map editor is not wired")
	if not may_edit():
		GSLog.info(CHANNEL, "map editor refused: no permission", {"actor": str(actor())})
		return GSResult.fail(GSError.CODE_FORBIDDEN, "map editing needs the workbench permission")
	var cam: Camera3D = null
	var edit_ray := ray_fn
	if flat:
		_plane = GSGameMapEditPlane.new()
		_plane.camera2d_fn = camera2d_fn
		add_child(_plane)
		cam = _plane.camera
		world = _plane.content
		edit_ray = Callable(GSGameMapEditPlane, "ray")
	else:
		cam = camera_fn.call()
	var map_id := str(map_id_fn.call())
	if cam == null or map_id.is_empty():
		return GSResult.fail(GSError.CODE_STATE, "no camera or map to edit")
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
	if _plane != null:
		_plane.gizmo_host = editor
	editor.call("load_points", shown_fn.call() if shown_fn.is_valid() else [])
	editor.connect("changed", _on_changed)
	_build_help()
	GSLog.info(CHANNEL, "map editor on", {"map": map_id, "actor": str(actor())})
	active_changed.emit(true)
	return GSResult.success(true)


func stop() -> GSResult:
	if editor == null:
		return GSResult.success(false)
	editor.queue_free()
	editor = null
	if _plane != null:
		_plane.queue_free()
		_plane = null
	if _layer != null:
		_layer.queue_free()
		_layer = null
		_help = null
	active_changed.emit(false)
	return GSResult.success(true)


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


func _build_help() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 120
	_help = Label.new()
	_help.text = HELP
	# The middle half of the bottom edge, wrapped: the corners hold the health, ammo and minimap of most games.
	_help.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	_help.anchor_left = 0.25
	_help.anchor_right = 0.75
	_help.offset_left = 0.0
	_help.offset_right = 0.0
	_help.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_help.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_help.offset_bottom = -8.0
	_help.offset_top = -8.0
	_help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_help.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_help.add_theme_color_override(&"font_outline_color", Color.BLACK)
	_help.add_theme_constant_override(&"outline_size", 4)
	_layer.add_child(_help)
	add_child(_layer)


func is_world_active() -> bool:
	return world_editor != null


func toggle_world() -> GSResult:
	return stop_world() if is_world_active() else start_world()


## Opens the world-doc editor on [member world_doc_fn]'s json, closing the spawn editor first. Fails (and changes nothing) without GameSpice Spawn, a world, a camera, a world json or the permission; a world json that does not load (or whose edits file does not apply) fails with the reason.
func start_world() -> GSResult:
	if is_world_active():
		return GSResult.success(true)
	if not world_available():
		return GSResult.fail(GSError.CODE_STATE, "gs-spawn is not in this build")
	if world_fn.is_valid():
		world = world_fn.call() as Node
	if world == null or not camera_fn.is_valid() or not world_doc_fn.is_valid():
		return GSResult.fail(GSError.CODE_STATE, "the world editor is not wired")
	var permitted := bool(world_permit_fn.call()) if world_permit_fn.is_valid() else may_edit()
	if not permitted:
		GSLog.info(CHANNEL, "world editor refused: no permission", {"actor": str(actor())})
		return GSResult.fail(GSError.CODE_FORBIDDEN, "world editing needs the workbench permission")
	var path := str(world_doc_fn.call())
	var cam: Camera3D = camera_fn.call()
	if cam == null or path.is_empty():
		return GSResult.fail(GSError.CODE_STATE, "no camera or world json to edit")
	stop()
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
	ed.exported.connect(_on_world_exported)
	_world_layer = CanvasLayer.new()
	_world_layer.layer = 120
	var panel := WorldPanel.new()
	world_panel = panel
	_world_layer.add_child(panel)
	add_child(_world_layer)
	panel.attach(ed)
	GSLog.info(CHANNEL, "world editor on", {"path": path, "actor": str(actor())})
	active_changed.emit(true)
	return GSResult.success(true)


func stop_world() -> GSResult:
	if world_editor == null:
		return GSResult.success(false)
	world_editor.queue_free()
	world_editor = null
	world_panel = null
	if _world_layer != null:
		_world_layer.queue_free()
		_world_layer = null
	active_changed.emit(false)
	return GSResult.success(true)


func _on_world_exported(path: String) -> void:
	GSLog.info(CHANNEL, "world edits exported", {"path": path})
	world_exported.emit(path)

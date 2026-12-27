extends Node3D

## The in-game world-doc editor: opens a converted map's world json (`worlds/<id>/<id>.json`, GameSpice Spawn's `GSSpawnWorldDoc`), draws its spawns, control points, regen volumes and entities (`GSSpawnCheckView`), and edits them from the crosshair with undo and redo; tags spawns with the modes they play; runs `GSSpawnWorldCheck` as an overlay; exports the change as the edits file a maps repo commits (`GSSpawnWorldPatch`). GameSpice Spawn is loaded by path, never named, so a build without it only reports that. [code]GSGameMapEditMode.start_world[/code] places it; the panel ([code]gs_game_map_edit_world_panel.gd[/code]) draws [method summary] on [signal changed]. Nothing runs per frame: every redraw follows an edit or a key.

const SPAWN_EDIT := "res://addons/gs_spawn/edit/"
const DOC_SCRIPT := SPAWN_EDIT + "gs_spawn_world_doc.gd"
const PATCH_SCRIPT := SPAWN_EDIT + "gs_spawn_world_patch.gd"
const CHECK_SCRIPT := SPAWN_EDIT + "gs_spawn_world_check.gd"
const VIEW_SCRIPT := SPAWN_EDIT + "gs_spawn_check_view.gd"
const Pick := preload("gs_game_map_edit_world_pick.gd")
const Export := preload("gs_game_map_edit_world_export.gd")
const Marker := preload("gs_game_map_edit_world_marker.gd")
const Phys := preload("../core/gs_game_map_phys.gd")
const LISTS: PackedStringArray = ["spawns", "control_points", "volumes", "entities", "props"]
const LIST_NAMES := {"spawns": "spawn", "control_points": "control point", "volumes": "volume", "entities": "entity", "props": "prop"}
const TEAMS: PackedStringArray = ["any", "red", "blue"]
const OWNERS: PackedStringArray = ["", "red", "blue"]
const VOLUME_TEAMS: Array[int] = [0, 2, 3]

## After any edit, selection, overlay, export or status change: the panel redraws from [method summary].
signal changed
## The edits file was written (its path).
signal exported(path: String)

var camera: Camera3D = null
## Callable(from: Vector3, dir: Vector3) -> {position, normal} or {}: the game's physics ray, for placing and moving.
var ray_fn: Callable = Callable()
## Callable() -> bool: the player is typing; keys are left alone.
var typing_fn: Callable = Callable()
## Aim from the middle of the screen (a first-person game) rather than the mouse.
var aim_centre := true
## The mode tags keys 1..9 toggle on a spawn, in order (no limit; past 9 they are reachable through [method toggle_tag]).
var mode_tags: PackedStringArray = ["ffa", "tdm", "gungame", "cp"]
## The modes the check overlay cycles through after "every mode"; empty uses [member mode_tags].
var check_modes: PackedStringArray = []
## Modes the map's own zone plays, handed to the check.
var zone_modes: PackedStringArray = []
## The entity classes N places, K cycles.
var entity_classes: PackedStringArray = ["info_target", "item_healthkit_medium", "item_ammopack_medium"]
## Undo steps kept; 0 keeps every step.
var history_limit := 0
var nudge_step := 0.25
var nudge_big := 1.0
var yaw_step := 15.0
var radius_step := 0.5
var scale_step := 1.25
var locker_size := Vector3(1.6, 2.4, 1.6)
var pick_radius := 0.75
## Callable(from, to) -> bool (true when blocked) for the check; unset uses this world's physics space.
var check_ray_fn: Callable = Callable()
## Callable(p) -> Vector3, the nearest navigation point; unset skips the off-nav rule.
var nav_fn: Callable = Callable()

## The open GSSpawnWorldDoc (duck-typed), or null.
var doc: RefCounted = null
var view: Node3D = null
## The selection marker (gs_game_map_edit_world_marker.gd), made with the view.
var marker: Node3D = null
var world_path := ""
var map_id := ""
var sel_list := ""
var sel_key := ""
var entity_index := 0
var check_on := false
var check_mode := ""
var check: Dictionary = {}
var status := ""
var help_shown := true
var last_export := ""

var _raw_world: Dictionary = {}
var _earlier: Dictionary = {}
var _doc_script: Script = null
var _patch_script: Script = null
var _checker: Object = null


static func available() -> bool:
	return ResourceLoader.exists(DOC_SCRIPT) and ResourceLoader.exists(VIEW_SCRIPT)


## Opens the world json at [param path] (with the edits file beside it applied first, so the editor shows what the maps repo ships). Returns "" or why it could not; a failure leaves nothing open.
func open(path: String, id: String = "") -> String:
	if not available():
		return "gs-spawn is not in this build"
	_doc_script = load(DOC_SCRIPT)
	_patch_script = load(PATCH_SCRIPT)
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		return "cannot read %s" % path
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return "%s is not a JSON object" % path
	var opened := (parsed as Dictionary).duplicate(true)
	var the_id := id if not id.is_empty() else path.get_file().get_basename()
	var edits_path := Export.target_path(_patch_script, path, the_id)
	var earlier: Dictionary = _patch_script.call(&"load_file", edits_path)
	var note := ""
	if not earlier.is_empty():
		var res: Dictionary = _patch_script.call(&"apply", opened, earlier)
		var errs: PackedStringArray = res.get("errors", PackedStringArray())
		if not errs.is_empty():
			return "%s does not apply to %s: %s" % [edits_path, path, "; ".join(errs)]
		note = " with %d earlier edits" % (earlier.get("ops", []) as Array).size()
	var d: RefCounted = _doc_script.new()
	(d.get(&"history") as Object).set(&"limit", history_limit)
	d.call(&"open", opened, the_id)
	var errors: PackedStringArray = d.get(&"errors")
	if not errors.is_empty():
		return "; ".join(errors)
	doc = d
	world_path = path
	map_id = the_id
	_raw_world = parsed as Dictionary
	_earlier = earlier
	_checker = (load(CHECK_SCRIPT) as Script).new()
	if view == null:
		view = (load(VIEW_SCRIPT) as Script).new()
		view.name = "WorldEditView"
		add_child(view)
	if marker == null:
		marker = Marker.new()
		add_child(marker)
	sel_list = ""
	sel_key = ""
	_take_layer_phys()
	_after_edit("opened %s%s" % [path.get_file(), note])
	return ""


func is_open() -> bool:
	return doc != null


# --- selection and aim ---

func select(list: String, key: String) -> void:
	sel_list = list
	sel_key = key
	_after_edit("selected %s" % name_of(list, key) if not key.is_empty() else "nothing selected", false)


func selected_item() -> Dictionary:
	if doc == null or sel_key.is_empty():
		return {}
	return doc.call(&"item", sel_list, sel_key)


## The aim ray: `{from, dir}` through the middle of the screen (or the mouse), {} without a camera.
func aim() -> Dictionary:
	if camera == null or not camera.is_inside_tree():
		return {}
	var m := get_viewport().get_visible_rect().size / 2.0 if aim_centre else get_viewport().get_mouse_position()
	return {"from": camera.project_ray_origin(m), "dir": camera.project_ray_normal(m)}


## What the aim hits in the world: {position, normal} or {}.
func aim_hit() -> Dictionary:
	var a := aim()
	if a.is_empty() or not ray_fn.is_valid():
		return {}
	return ray_fn.call(a["from"], a["dir"])


## Selects the item under the ray (or clears the selection); returns its key.
func click(from: Vector3, dir: Vector3) -> String:
	if doc == null:
		return ""
	var hit := Pick.pick(doc, _doc_script, LISTS, from, dir, pick_radius)
	select(str(hit.get("list", "")), str(hit.get("key", "")))
	return sel_key


# --- edits ---

## Adds a [param kind] (`spawn`, `control_point`, `locker`, `entity`) standing at [param at], a spawn facing along [param facing]; selects it and returns its key.
func place(kind: String, at: Vector3, facing: Vector3 = Vector3.FORWARD) -> String:
	if doc == null:
		return ""
	var list := ""
	var it: Dictionary = {}
	match kind:
		"spawn":
			list = "spawns"
			var flat := Vector3(facing.x, 0.0, facing.z)
			var yaw := rad_to_deg(atan2(-flat.x, -flat.z)) if flat.length() > 0.01 else 0.0
			it = _doc_script.call(&"new_spawn", at, fposmod(yaw, 360.0))
		"control_point":
			list = "control_points"
			it = doc.call(&"new_control_point", at)
		"locker":
			list = "volumes"
			it = _doc_script.call(&"new_locker", at + Vector3.UP * locker_size.y * 0.5, locker_size)
		"entity":
			if entity_classes.is_empty():
				_after_edit("no entity classes to place", false)
				return ""
			list = "entities"
			it = _doc_script.call(&"new_entity", entity_classes[entity_index % entity_classes.size()], at)
		_:
			return ""
	var key := str(doc.call(&"add", list, it))
	sel_list = list
	sel_key = key
	_after_edit("added %s" % name_of(list, key))
	return key


## [method place] at the crosshair hit.
func place_at_aim(kind: String) -> String:
	var hit := aim_hit()
	if hit.is_empty():
		_after_edit("nothing under the crosshair to place on", false)
		return ""
	var a := aim()
	return place(kind, hit["position"], a.get("dir", Vector3.FORWARD))


## Moves the selected item to stand at [param at] (a volume sits on it).
func move_to(at: Vector3) -> bool:
	var it := selected_item()
	if it.is_empty():
		return _refuse("select something to move")
	if sel_list == "props":
		return _refuse("a map's own prop stays where the map has it")
	var p := at
	if sel_list == "volumes":
		var box: AABB = _doc_script.call(&"bounds_of", it)
		p += Vector3.UP * box.size.y * 0.5
	return _apply(_doc_script.call(&"move_fields", sel_list, it, p), "moved")


func move_to_aim() -> bool:
	var hit := aim_hit()
	if hit.is_empty():
		return _refuse("nothing under the crosshair to move to")
	return move_to(hit["position"])


func nudge(delta: Vector3) -> bool:
	var it := selected_item()
	if it.is_empty():
		return _refuse("select something to nudge")
	if sel_list == "props":
		return _refuse("a map's own prop stays where the map has it")
	var p: Vector3 = _doc_script.call(&"position_of", sel_list, it)
	return _apply(_doc_script.call(&"move_fields", sel_list, it, p + delta), "nudged")


func turn(degrees: float) -> bool:
	var it := selected_item()
	if sel_list != "spawns":
		return _refuse("only spawns face a way")
	return _apply({"yaw": snappedf(fposmod(float(it.get("yaw", 0.0)) + degrees, 360.0), 0.01)}, "turned")


## The next team: a spawn's `team`, a control point's `owner`, a volume's numeric `team`.
func cycle_team() -> bool:
	var it := selected_item()
	match sel_list:
		"spawns":
			var t := str(_doc_script.call(&"team_of", it))
			return _apply({"team": TEAMS[(TEAMS.find(t) + 1) % TEAMS.size()]}, "team")
		"control_points":
			var o := str(it.get("owner", ""))
			return _apply({"owner": OWNERS[(maxi(OWNERS.find(o), 0) + 1) % OWNERS.size()]}, "owner")
		"volumes":
			var n := VOLUME_TEAMS.find(int(it.get("team", 0)))
			return _apply({"team": VOLUME_TEAMS[(maxi(n, 0) + 1) % VOLUME_TEAMS.size()]}, "team")
	return _refuse("select a spawn, control point or volume to change its team")


func toggle_disabled() -> bool:
	var it := selected_item()
	if it.is_empty():
		return _refuse("select something to disable")
	if sel_list == "props":
		return _refuse("a map's own prop stays where the map has it")
	var off := not bool(it.get("disabled", false))
	var base: Dictionary = doc.call(&"base_item", sel_list, sel_key)
	return _apply({"disabled": true if off else (false if base.has("disabled") else null)}, "disabled" if off else "enabled")


## Grows ([param step] > 0) or shrinks a control point's radius or a volume's box.
func resize(step: int) -> bool:
	var it := selected_item()
	match sel_list:
		"control_points":
			var r := float(it.get("radius", 3.6576)) + float(step) * radius_step
			return _apply({"radius": snappedf(maxf(r, radius_step), 0.0001)}, "radius")
		"volumes":
			var f := scale_step if step > 0 else 1.0 / scale_step
			var c: Vector3 = (_doc_script.call(&"bounds_of", it) as AABB).get_center()
			var brushes: Array = []
			for brush: Variant in it.get("brushes", []) as Array:
				var planes: Array = []
				for plane: Variant in brush as Array:
					var q := plane as Array
					var n := Vector3(float(q[0]), float(q[1]), float(q[2]))
					var at_c := n.dot(c)
					planes.append([q[0], q[1], q[2], snappedf(at_c + (float(q[3]) - at_c) * f, 0.00001)])
				brushes.append(planes)
			return _apply({"brushes": brushes}, "resized")
	return _refuse("select a control point or volume to resize")


## Turns mode tag [param index] of [member mode_tags] on or off for the selected spawn (no tag = every mode).
func toggle_tag(index: int) -> bool:
	if sel_list != "spawns":
		return _refuse("select a spawn to tag its modes")
	if index < 0 or index >= mode_tags.size():
		return _refuse("no mode tag %d" % (index + 1))
	var modes: PackedStringArray = _doc_script.call(&"modes_of", selected_item())
	var tag := mode_tags[index]
	var on := not modes.has(tag)
	if on:
		modes.append(tag)
	else:
		modes.remove_at(modes.find(tag))
	return _apply({"modes": Array(modes) if not modes.is_empty() else null}, "%s %s" % [tag, "on" if on else "off"])


func clear_tags() -> bool:
	if sel_list != "spawns":
		return _refuse("select a spawn to clear its modes")
	return _apply({"modes": null}, "modes cleared")


func remove_selected() -> bool:
	if doc == null or sel_key.is_empty():
		return _refuse("select something to remove")
	if sel_list == "props":
		return _refuse("a map's own prop stays where the map has it")
	var key := sel_key
	var what := name_of(sel_list, key)
	if not bool(doc.call(&"remove", sel_list, key)):
		return _refuse("cannot remove %s" % what)
	sel_list = ""
	sel_key = ""
	_after_edit("removed %s" % what)
	return true


func undo() -> bool:
	if doc == null or not bool(doc.call(&"undo")):
		return _refuse("nothing to undo")
	_keep_selection()
	_mirror_phys()
	_after_edit("undone")
	return true


func redo() -> bool:
	if doc == null or not bool(doc.call(&"redo")):
		return _refuse("nothing to redo")
	_keep_selection()
	_mirror_phys()
	_after_edit("redone")
	return true


func cycle_entity_class(step: int = 1) -> void:
	if entity_classes.is_empty():
		return
	entity_index = posmod(entity_index + step, entity_classes.size())
	_after_edit("placing %s" % entity_classes[entity_index], false)


# --- validation overlay ---

## Turning the overlay on also folds the key table away (the findings need the room at 1080p); H brings it back.
func set_check(on: bool) -> void:
	if on and not check_on:
		help_shown = false
	check_on = on
	if not on:
		check = {}
	_after_edit("check %s" % ("on" if on else "off"), on)


## Steps the overlay through "every mode" and each of [member check_modes] (or [member mode_tags]).
func cycle_check_mode(step: int = 1) -> void:
	var modes := PackedStringArray([""])
	modes.append_array(check_modes if not check_modes.is_empty() else mode_tags)
	check_mode = modes[posmod(modes.find(check_mode) + step, modes.size())]
	_after_edit("checking %s" % (check_mode if not check_mode.is_empty() else "every mode"), check_on)


func run_check() -> Dictionary:
	if doc == null or _checker == null:
		return {}
	var ray := check_ray_fn
	if not ray.is_valid() and is_inside_tree():
		ray = _checker.get_script().call(&"space_ray", get_world_3d())
	_checker.set(&"ray_fn", ray)
	_checker.set(&"nav_fn", nav_fn)
	check = _checker.call(&"run", doc, check_mode, zone_modes)
	return check


# --- export ---

## Writes the edits file: the earlier edits then this session's, or only this session's with [param replace]. `{ok, path, ops, error}`.
func export_edits(replace: bool = false) -> Dictionary:
	if doc == null:
		return {"ok": false, "path": "", "ops": 0, "error": "no world is open"}
	var path := Export.target_path(_patch_script, world_path, map_id)
	var session: Dictionary = _patch_script.call(&"diff", doc)
	var m := Export.merged(_patch_script, _raw_world, _earlier, session, replace)
	var ops := (m["patch"] as Dictionary).get("ops", []) as Array
	var err := str(m["error"])
	if err.is_empty():
		err = Export.write(_patch_script, path, m["patch"])
	if not err.is_empty():
		_after_edit("export failed: %s" % err, false)
		return {"ok": false, "path": path, "ops": ops.size(), "error": err}
	if replace:
		_earlier = {}
	last_export = path
	_after_edit("exported %d edits to %s" % [ops.size(), path], false)
	exported.emit(path)
	return {"ok": true, "path": path, "ops": ops.size(), "error": ""}


# --- what the panel draws ---

## Everything the panel shows, as values: map, counts, history, selection, tags, check, status.
func summary() -> Dictionary:
	var out := {"map": map_id, "path": world_path, "open": doc != null, "status": status, "help": help_shown,
		"entity_class": entity_classes[entity_index % entity_classes.size()] if not entity_classes.is_empty() else "",
		"check_on": check_on, "check_mode": check_mode, "last_export": last_export}
	if doc == null:
		return out
	var counts := {}
	for list in LISTS:
		counts[list] = int(doc.call(&"count", list))
	out["counts"] = counts
	var history := doc.get(&"history") as Object
	out["undo"] = int(history.call(&"undo_count"))
	out["redo"] = int(history.call(&"redo_count"))
	out["edits"] = ((_patch_script.call(&"diff", doc) as Dictionary).get("ops", []) as Array).size()
	out["selected"] = _describe_selected()
	var tags: Array = []
	var modes: PackedStringArray = _doc_script.call(&"modes_of", selected_item()) if sel_list == "spawns" else PackedStringArray()
	for i in mode_tags.size():
		tags.append({"tag": mode_tags[i], "on": modes.has(mode_tags[i]), "key": str(i + 1) if i < 9 else ""})
	out["tags"] = tags
	out["tags_live"] = sel_list == "spawns"
	if check_on:
		var rules := {}
		for f: Variant in check.get("findings", []) as Array:
			var rule := str((f as Dictionary).get("rule", ""))
			rules[rule] = int(rules.get(rule, 0)) + 1
		out["rules"] = rules
		out["findings"] = check.get("findings", [])
		out["skipped"] = check.get("skipped", PackedStringArray())
		out["bad_selected"] = (check.get("bad", {}) as Dictionary).get(sel_key, PackedStringArray())
	return out


## A readable name for an item ("spawn 3 (red)", "spawn 4 (any team, new)", "point A", "regen 1"), from
## GameSpice Spawn's [code]GSSpawnCheckView.label_of[/code] (given the doc, so new items number after
## the loaded ones); the list and raw key on an older addon.
# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
func name_of(list: String, key: String) -> String:
	if list == "props" and doc != null and int(doc.call(&"index_of", list, key)) >= 0:
		var prop: Dictionary = doc.call(&"item", list, key)
		return "%s #%d" % [str(prop.get("model", "prop")).get_file().get_basename(), int(doc.call(&"index_of", list, key))]
	if doc != null and view != null and view.has_method(&"label_of") and int(doc.call(&"index_of", list, key)) >= 0:
		var it: Variant = doc.call(&"item", list, key)
		if view.get_method_argument_count(&"label_of") >= 4:
			return str(view.call(&"label_of", list, key, it, doc))
		return str(view.call(&"label_of", list, key, it))
	return "%s %s" % [LIST_NAMES.get(list, list), key]


func _describe_selected() -> PackedStringArray:
	var lines := PackedStringArray()
	var it := selected_item()
	if it.is_empty():
		return lines
	var p: Vector3 = _doc_script.call(&"position_of", sel_list, it)
	lines.append("%s  %s" % [name_of(sel_list, sel_key), str(it.get("classname", ""))])
	lines.append("at  %.2f  %.2f  %.2f" % [p.x, p.y, p.z])
	match sel_list:
		"spawns":
			lines.append("team %s   yaw %.0f" % [str(_doc_script.call(&"team_of", it)), float(it.get("yaw", 0.0))])
		"control_points":
			lines.append("owner %s   radius %.2f m   order %d" % [str(it.get("owner", "")) if str(it.get("owner", "")) != "" else "none", float(it.get("radius", 0.0)), int(it.get("order", 0))])
		"volumes":
			var box: AABB = _doc_script.call(&"bounds_of", it)
			lines.append("team %s   size %.1f x %.1f x %.1f" % [str(_doc_script.call(&"team_of", it)), box.size.x, box.size.y, box.size.z])
	if sel_list == "props":
		lines.append(Phys.describe(it.get("phys")))
	if bool(it.get("disabled", false)):
		lines.append("DISABLED")
	return lines


# --- input ---

func _unhandled_input(event: InputEvent) -> void:
	if doc == null:
		return
	if typing_fn.is_valid() and bool(typing_fn.call()):
		return
	if event is InputEventMouseButton and event.pressed and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		var a := aim()
		if not a.is_empty():
			click(a["from"], a["dir"])
			get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed:
		if handle_key(event as InputEventKey):
			get_viewport().set_input_as_handled()


## One key of the editor; true when it was the editor's. Repeats only move things.
func handle_key(k: InputEventKey) -> bool:
	var code := k.keycode
	if k.ctrl_pressed:
		match code:
			KEY_Z:
				if k.shift_pressed:
					redo()
				else:
					undo()
				return true
			KEY_Y:
				redo()
				return true
			KEY_S:
				export_edits(k.shift_pressed)
				return true
		return false
	var step := nudge_big if k.shift_pressed else nudge_step
	match code:
		KEY_LEFT:
			return _nudge_cam(Vector3.LEFT * step)
		KEY_RIGHT:
			return _nudge_cam(Vector3.RIGHT * step)
		KEY_UP:
			return _nudge_cam(Vector3.FORWARD * step)
		KEY_DOWN:
			return _nudge_cam(Vector3.BACK * step)
		KEY_PAGEUP:
			return nudge(Vector3.UP * step) or true
		KEY_PAGEDOWN:
			return nudge(Vector3.DOWN * step) or true
	if k.echo:
		return false
	if code >= KEY_1 and code <= KEY_9:
		return toggle_tag(code - KEY_1) or true
	match code:
		KEY_P:
			place_at_aim("spawn")
		KEY_C:
			place_at_aim("control_point")
		KEY_L:
			place_at_aim("locker")
		KEY_N:
			place_at_aim("entity")
		KEY_K:
			cycle_entity_class(-1 if k.shift_pressed else 1)
		KEY_M:
			move_to_aim()
		KEY_Q:
			turn(yaw_step)
		KEY_E:
			turn(-yaw_step)
		KEY_T:
			cycle_team()
		KEY_X:
			toggle_disabled()
		KEY_BRACKETLEFT:
			resize(-1)
		KEY_BRACKETRIGHT:
			resize(1)
		KEY_0:
			clear_tags()
		KEY_V:
			set_check(not check_on)
		KEY_COMMA:
			cycle_check_mode(-1)
		KEY_PERIOD:
			cycle_check_mode(1)
		KEY_DELETE, KEY_BACKSPACE:
			remove_selected()
		KEY_H:
			help_shown = not help_shown
			changed.emit()
		_:
			return false
	return true


# A nudge along the camera's flattened axes, so the arrows move the item the way the player looks.
func _nudge_cam(local: Vector3) -> bool:
	var basis := Basis.IDENTITY
	if camera != null:
		var fwd := -camera.global_transform.basis.z
		fwd.y = 0.0
		if fwd.length() > 0.01:
			basis = Basis.looking_at(fwd.normalized(), Vector3.UP)
	return nudge(basis * local) or true


# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
func _apply(fields: Dictionary, what: String) -> bool:
	if doc == null or sel_key.is_empty():
		return _refuse("select something first")
	if not bool(doc.call(&"edit", sel_list, sel_key, fields)):
		return _refuse("%s: no change" % what)
	if sel_list == "props":
		_mirror_phys()
	_after_edit("%s: %s" % [name_of(sel_list, sel_key), what])
	return true


func _refuse(why: String) -> bool:
	_after_edit(why, false)
	return false


func _keep_selection() -> void:
	if not sel_key.is_empty() and int(doc.call(&"index_of", sel_list, sel_key)) < 0:
		sel_list = ""
		sel_key = ""


# Re-runs the check (only when [param recheck] and the overlay is on), redraws the gizmos, tells the panel.
func _after_edit(what: String, recheck: bool = true) -> void:
	status = what
	if check_on and recheck:
		run_check()
	if view != null:
		view.set(&"selected", sel_key)
		view.call(&"rebuild", doc, check if check_on else {})
	if marker != null:
		var it := selected_item()
		marker.call(&"show_at", _doc_script.call(&"position_of", sel_list, it) if not it.is_empty() else Vector3.ZERO, not it.is_empty())
	changed.emit()


## Makes the selected prop of the map move ([param phys] is a `phys` record) or stay put (null). One undo step, and the
## open map layer has it at once, so the match shows it before the map is saved.
func set_phys(phys: Variant) -> bool:
	if sel_list != "props":
		return _refuse("select a prop of the map")
	if phys != null and not selected_item().has("stand_in"):
		return _refuse("this prop has no body to move: convert the map again")
	return _apply(_doc_script.call(&"phys_fields", phys), "physics")


## What the map's layer already says about its props, put in the document without a step to undo.
func _take_layer_phys() -> void:
	var layers := GSGameMapLayers.current(map_id)
	if layers == null:
		return
	var keys: PackedStringArray = PackedStringArray(doc.call(&"keys", "props"))
	var taken: Dictionary = layers.layer.table(GSGameMapLayer.MAP_PROPS)
	for id: String in taken:
		var item: Dictionary = taken[id]
		var index := int(item.get("index", -1))
		if index < 0 or index >= keys.size():
			continue
		var it: Dictionary = doc.call(&"item", "props", keys[index])
		if not Phys.same_prop(it, item):
			continue
		var phys: Variant = item.get("phys")
		it.merge(_doc_script.call(&"phys_fields", phys if phys is Dictionary else null), true)
		for key: String in ["phys", "phys_edit"]:
			if it.get(key) == null:
				var _gone := it.erase(key)


## Puts the props whose physics differ from the file's in the open layer, and takes out those that no longer do.
# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
func _mirror_phys() -> void:
	var layers := GSGameMapLayers.current(map_id)
	if layers == null or doc == null:
		return
	var own: Array = (doc.get(&"world") as Dictionary).get("props", [])
	var was: Array = _raw_world.get("props", [])
	var there: Dictionary = layers.layer.table(GSGameMapLayer.MAP_PROPS)
	var ops: Array = []
	for i in mini(own.size(), was.size()):
		var it: Dictionary = own[i]
		var id := Phys.item_id(i)
		var phys: Variant = it.get("phys")
		if Phys.same_phys(phys, (was[i] as Dictionary).get("phys")):
			if there.has(id):
				ops.append({"kind": GSGameMapLayer.MAP_PROPS, "id": id, "item": {}})
			continue
		if there.has(id) and Phys.same_phys(phys, (there[id] as Dictionary).get("phys")):
			continue
		ops.append({"kind": GSGameMapLayer.MAP_PROPS, "id": id, "item": {"index": i, "model": it.get("model", ""),
			"at": it.get("at", []), "phys": phys if phys is Dictionary else false, "row": Phys.row_of(it)}})
	if ops.is_empty():
		return
	var res := layers.layer.apply_ops(ops)
	if not res.ok:
		status = res.error.message

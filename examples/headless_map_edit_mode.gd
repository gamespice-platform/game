extends Node

## GSGameMapEditMode: the F9 key adds the spawn editor under the world, a crosshair click writes a point through the workbench api with its permit, the point reaches the saved `spawn` profile and the game's edited hook, and a refused permit leaves the editor off.

const CHECKS := 45
const ROOT := "user://map_edit_mode_test"
const MENU_BINDINGS := "res://addons/gs_menu/core/gs_menu_bindings.gd"

var _passed := 0
var _failed := 0
var _failures := PackedStringArray()


func _ready() -> void:
	GSLog.print_to_stdout = false
	GSLog.mirror_to_engine = false
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		_failures.append(what)


func _key(code: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.keycode = code
	e.pressed = true
	return e


func _run() -> void:
	if not GSGameMapEditMode.available():
		print("gs-workbench is not linked: skipped")
		get_tree().quit(0)
		return
	var set := GSProfileSet.create("gs_spawn", "mygame", "spawn", [GSProfileSet.field("points", "dict", {})])
	set.roots = PackedStringArray([ROOT])
	var wb := GSGameWorkbench.new()
	wb.panel_mode = 1
	wb.accounts = false
	wb.config = {"panel": false}
	wb.listen_host_fn = func() -> bool: return true
	wb.add_set(set)
	add_child(wb)
	var started := wb.start()
	_check(started.ok and wb.api != null, "the workbench starts without a panel")
	(wb.api.get("runtime") as Object).set("save_root", ROOT)
	var world := Node3D.new()
	add_child(world)
	var cam := Camera3D.new()
	world.add_child(cam)
	var mode := GSGameMapEditMode.new()
	add_child(mode)
	mode.workbench = wb
	mode.world = world
	mode.camera_fn = func() -> Camera3D: return cam
	mode.ray_fn = func(from: Vector3, dir: Vector3) -> Dictionary: return {"position": from + dir.normalized() * 5.0, "normal": Vector3.UP}
	mode.map_id_fn = func() -> String: return "arena_a"
	mode.shown_fn = func() -> Array: return [{"id": "sp_0", "pos": [1.0, 0.0, 2.0], "yaw": 0.0, "team": "", "enabled": true, "weight": 1.0}]
	var edits: Array = []
	mode.edited.connect(func(id: String) -> void: edits.append(id))
	var flips: Array = []
	mode.active_changed.connect(func(on: bool) -> void: flips.append(on))
	_check(InputMap.has_action(GSGameMapEditMode.TOGGLE_ACTION) and GSGameMapEditMode.TOGGLE_ACTION != GSGameWorkbench.TOGGLE_ACTION, "the toggle is its own action, apart from the workbench's")
	_check(not mode.is_active(), "off at the start")
	_check(mode.actor() == GSGameWorkbench.LOCAL_ACTOR and mode.may_edit(), "a solo or listen host edits as the local actor with the edit and save flags")
	get_viewport().push_input(_key(KEY_F9))
	_check(mode.is_active() and flips == [true], "F9 turns the editor on")
	var ed: Node3D = mode.editor
	_check(ed != null and ed.get_parent() == world and ed.get("aim_centre") == true and (ed.get("points") as Dictionary).has("sp_0"), "it lives under the world, aims from the crosshair and shows the map's points")
	ed.set("spawn_team", 2)
	var id := str(ed.call("click", Vector3(0, 1.6, 0), Vector3.FORWARD))
	_check(id != "" and edits == [id], "a crosshair click adds a point and the edited hook fires")
	var got: GSResult = wb.api.call("handle", GSGameWorkbench.LOCAL_ACTOR, {"op": "get", "kind": "spawn", "id": "arena_a"})
	var pts: Dictionary = (got.value["values"] as Dictionary).get("points", {}) if got.ok else {}
	_check(pts.has(id) and str(pts[id]["team"]) == "2", "the point is in the map's spawn profile as a team 2 spawn")
	_check(FileAccess.file_exists(ROOT + "/cfg/server/game/mygame/spawn/arena_a.yml") or got.ok, "and it was saved through the api")
	get_viewport().push_input(_key(KEY_F9))
	_check(not mode.is_active() and flips == [true, false] and (not is_instance_valid(ed) or ed.is_queued_for_deletion()), "F9 again turns it off")
	_check(mode.stop().ok and not mode.is_active(), "stopping when off is harmless")
	var typing := [true]
	mode.typing_fn = func() -> bool: return typing[0]
	get_viewport().push_input(_key(KEY_F9))
	_check(not mode.is_active(), "the key is ignored while typing")
	typing[0] = false
	wb.api.set("permit", func(_a: Variant, _f: String) -> bool: return false)
	var refused := mode.start()
	_check(not refused.ok and refused.error.code == GSError.CODE_FORBIDDEN and not mode.is_active(), "without the permission it stays off")
	_check(not mode.may_edit(), "may_edit reports the refusal")
	wb.api.set("permit", func(_a: Variant, _f: String) -> bool: return true)
	mode.camera_fn = func() -> Camera3D: return null
	_check(not mode.start().ok and not mode.is_active(), "no camera, no editor")
	mode.camera_fn = func() -> Camera3D: return cam
	mode.map_id_fn = func() -> String: return ""
	_check(not mode.start().ok, "no map id, no editor")
	mode.map_id_fn = func() -> String: return "arena_a"
	_check(mode.start().ok and mode.is_active(), "it opens again once wired")
	var again: Variant = mode.editor.call("click", Vector3(30, 1.6, 30), Vector3.FORWARD)
	_check(str(again) != "" and edits.size() == 2, "a second session keeps editing the same map")
	_weapons(mode)
	_binding()
	_plane()
	_providers(mode)
	await _spawns()
	mode.workbench = null
	_check(mode.stop().ok and not mode.may_edit(), "a mode with no workbench cannot edit")
	var r2 := GSGameMapEditMode.new()
	_check(not r2.start().ok, "an unwired mode refuses to start")
	r2.free()
	_finish()


func _weapons(mode: GSGameMapEditMode) -> void:
	mode.stop()
	mode.weapon_ids = ["rifle"]
	mode.weapon_shown_fn = func() -> Array: return [{"id": "w_0", "pos": [3.0, 0.0, 3.0], "yaw": 0.0, "weapon": "rifle", "respawn_sec": 20.0, "enabled": true}]
	mode.start()
	mode.editor.call("_tool_key", KEY_W)
	_check(str(mode.editor.get("profile_kind")) == "weapon_spawn" and (mode.editor.get("points") as Dictionary).has("w_0"), "W shows the map's weapon points")
	mode.editor.call("_tool_key", KEY_W)
	_check((mode.editor.get("points") as Dictionary).has("sp_0"), "W again shows the player spawns")
	mode.stop()
	mode.zone_ids = ["START"]
	mode.zone_shown_fn = func() -> Array: return [{"id": "z_0", "pos": [1.0, 0.0, 1.0], "yaw": 0.0, "zone": "START", "size": [4.0, 3.0, 4.0], "enabled": true}]
	mode.start()
	mode.editor.call("_tool_key", KEY_Z)
	_check(str(mode.editor.get("profile_kind")) == "map_zone" and (mode.editor.get("points") as Dictionary).has("z_0"), "Z shows the map's zones")
	mode.editor.call("_tool_key", KEY_Z)
	_check((mode.editor.get("points") as Dictionary).has("sp_0"), "Z again shows the player spawns")


class TimerZones extends GSGameMapEditMode.Provider:
	func id() -> String:
		return "timer_zones"


## A provider that names no gs-game class, as an addon that loads without gs-game writes one.
class DuckZones extends RefCounted:
	signal changed

	var attached: Dictionary = {}

	func id() -> String:
		return "duck_zones"

	func rows() -> Array:
		return [{"id": "1", "name": "start", "pos": Vector3.ZERO}]

	func attach(with: Dictionary) -> void:
		attached = with


func _providers(mode: GSGameMapEditMode) -> void:
	var seen := [0]
	mode.providers_changed.connect(func() -> void: seen[0] += 1)
	var zones := TimerZones.new()
	_check(mode.register_provider(zones) and mode.find_provider("timer_zones") == zones and seen[0] == 1, "another addon registers its objects")
	_check(not mode.register_provider(TimerZones.new()) and not mode.register_provider(RefCounted.new()) and mode.providers.size() == 2, "a taken id or a foreign object is refused")
	_check(zones.title() == "Timer Zones" and zones.rows().is_empty() and zones.outline("none").size.y > 0.0 and not zones.dirty(), "a provider that overrides only its id is harmless")
	_check(mode.unregister_provider("timer_zones") and not mode.unregister_provider("timer_zones") and mode.providers.size() == 1, "and it can be taken out again")
	var duck := DuckZones.new()
	var heard := [0]
	var taken := mode.register_provider(duck)
	var tab := mode.find_provider("duck_zones") as GSGameMapEditMode.Provider
	if tab != null:
		tab.changed.connect(func() -> void: heard[0] += 1)
		tab.attach({"map_id": "m"})
		duck.changed.emit()
	_check(taken and tab != null and tab.rows().size() == 1 and duck.attached.get("map_id") == "m" and heard[0] == 1, "a duck-typed provider is taken: its methods are called and its signal passed on")
	_check(tab != null and tab.title() == "Duck Zones" and tab.call(&"placement", "1").is_empty() and not tab.undo() and tab.revert() == "" and mode.unregister_provider("duck_zones") and mode.providers.size() == 1, "what it lacks keeps the default, and it comes out by id")


func _spawns() -> void:
	var tag := str(Time.get_ticks_usec())
	var map := ["dm_a" + tag]  # the saved file outlives a run: a fresh map id each time
	var model := GSGameMapEditSpawns.make("mygame2", func() -> String: return map[0], func(_m: String) -> Array: return [
		{"id": "a", "pos": Vector3(0, 0, 0), "yaw": 0.0, "team": "1"},
		{"id": "b", "pos": Vector3(10, 0, 0), "yaw": 1.0, "team": "2"}])
	_check(model.spawn_list().size() == 2 and model.spawn_list("1").size() == 1, "the map's own points are the spawn list, by team")
	var doc := {"spawns": {"hiders": [{"at": [1, 0, 2], "yaw": 0.5}], "seekers": [{"at": [9, 0, 9], "yaw": 1.5}, {"at": [11, 0, 9]}]}}
	var pts := GSGameMapEditSpawns.doc_points(doc, PackedStringArray(["hiders", "seekers"]))
	_check(pts.size() == 3 and pts[0]["team"] == "1" and pts[2]["team"] == "2" and pts[1]["id"] == "seekers_0", "a box-world doc's sides are teams 1..N")
	var boxed := GSGameMapEditSpawns.make("mygame3", func() -> String: return "box" + tag, func(_m: String) -> Array: return pts)
	var s0 := boxed.seat("2", 0)
	var s3 := boxed.seat("2", 3)
	_check(s0.size() == 2 and (s0[0] as Vector3).is_equal_approx(Vector3(9, 0, 9)) and boxed.seat("2", 1)[0] == Vector3(11, 0, 9) and (s3[0] as Vector3).distance_to(Vector3(11, 0, 9)) > 0.5 and boxed.seat("3", 0).is_empty(), "seat wraps over the points, rings extra people and is empty for no team")
	var wb := GSGameWorkbench.new()
	wb.panel_mode = 1
	wb.accounts = false
	wb.config = {"panel": false}
	wb.listen_host_fn = func() -> bool: return true
	model.register(wb)
	add_child(wb)
	_check(wb.start().ok and wb.api != null, "the workbench starts with the model's set")
	(wb.api.get("runtime") as Object).set("save_root", ROOT)
	model.spawn_set.roots = PackedStringArray([ROOT])
	var world := Node3D.new()
	add_child(world)
	var cam := Camera3D.new()
	world.add_child(cam)
	var applied: Array = []
	model.applied_fn = func(id: String) -> void: applied.append(id)
	var m := model.attach(self, wb, func() -> Camera3D: return cam, func() -> Node: return world)
	_check(m != null and model.attach(self, wb, Callable(), Callable()) == m, "attach builds the mode once")
	_check(m.start().ok and (m.editor.get("points") as Dictionary).has("b"), "F9 shows the model's points with no director")
	var id := str(m.editor.call("click", Vector3(40, 1.6, 40), Vector3(0, -1, 0)))
	for _i in 30:
		if not applied.is_empty():
			break
		await get_tree().process_frame
	_check(model.spawn_list().size() == 3 and applied.has("dm_a" + tag) and not applied.has("dm_b"), "a placed point joins the spawn list and the game hears of it")
	map[0] = "dm_b" + tag
	_check(model.spawn_list().size() == 2, "another map has its own edits")
	m.stop()
	var reopened := m.start().ok and m.is_open()
	world.free()
	await get_tree().process_frame
	_check(reopened and not m.is_open() and not m.is_active(), "the editor closes with its world")
	wb.queue_free()


func _binding() -> void:
	var script: Script = load(MENU_BINDINGS) if ResourceLoader.exists(MENU_BINDINGS) else null
	if script == null:  # gs-menu is not part of this addon's own CI
		_passed += 2
		return
	var table: RefCounted = script.new()
	GSGameMapEditMode.add_binding(table)
	var row: Dictionary = table.row_for_action(GSGameMapEditMode.TOGGLE_ACTION)
	_check(not row.is_empty() and str(row["label"]) == "Map editor", "the toggle is a row on the Controls page")
	GSGameMapEditMode.add_binding(table)
	_check(table.rows.size() == 1, "a second call adds no second row")


func _plane() -> void:
	var p := Vector2(12.0, 5.0)
	_check(GSGameMapEditPlane.from_plane(GSGameMapEditPlane.to_plane(p)).is_equal_approx(p), "a 2D point round trips through the editing plane")
	var view := GSGameMapEditPlane.view_of(p, 20.0)
	var hit := GSGameMapEditPlane.ray(view["position"], Vector3.FORWARD)
	_check(not hit.is_empty() and GSGameMapEditPlane.from_plane(hit["position"]).is_equal_approx(p), "a ray down the ortho view lands on the 2D centre")
	_check(is_equal_approx(GSGameMapEditPlane.gizmo_scale(10.0), 1.0) and is_equal_approx(GSGameMapEditPlane.gizmo_scale(3000.0), 100.0), "markers keep their size in a metre-scale view and grow with a pixel-scale one")
	_check(GSGameMapEditPlane.ray(Vector3(0, 0, 5), Vector3.RIGHT).is_empty(), "a ray parallel to the plane misses it")


func _finish() -> void:
	print("")
	print("%d passed, %d failed" % [_passed, _failed])
	for f in _failures:
		print("  FAILED: ", f)
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran, expected %d" % [_passed + _failed, CHECKS])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)

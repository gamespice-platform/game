extends Node

## The world-doc editor of GSGameMapEditMode (Shift+F9): opens a converted map's world json, picks spawns, control points, volumes and entities from a ray, places, moves, turns, re-teams, resizes and tags them with modes, undoes and redoes, runs the check overlay, exports the edits file (merged with the one already there, or replacing it), reopens with the edits applied, refuses a file that no longer applies, and draws the 1080p panel. Skips when GameSpice Spawn is not linked.

const CHECKS := 73
const ROOT := "user://map_world_edit_test"
const EditWorld := preload("res://addons/gs_game/runtime/gs_game_map_edit_world.gd")
const EditPanel := preload("res://addons/gs_game/runtime/gs_game_map_edit_world_panel.gd")
const Pick := preload("res://addons/gs_game/runtime/gs_game_map_edit_world_pick.gd")

var _passed := 0
var _failed := 0
var _failures := PackedStringArray()
var _world_path := ""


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


func _key(code: Key, shift := false, ctrl := false) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.keycode = code
	e.shift_pressed = shift
	e.ctrl_pressed = ctrl
	e.pressed = true
	return e


static func _locker_brush(c: Vector3, h: Vector3) -> Array:
	var planes: Array = []
	for axis in 3:
		var n := Vector3.ZERO
		n[axis] = 1.0
		planes.append([n.x, n.y, n.z, c[axis] + h[axis]])
		planes.append([-n.x, -n.y, -n.z, -(c[axis] - h[axis])])
	return [planes]


static func fixture() -> Dictionary:
	return {"format": "gs-bsp-mesh", "map": "t1", "meshes": [{"kept": true}],
		"spawns": [
			{"at": [0.0, 0.0, 0.0], "classname": "info_player_teamspawn", "targetname": "", "team": "red", "yaw": 0.0},
			{"at": [10.0, 0.0, 0.0], "classname": "info_player_teamspawn", "targetname": "", "team": "blue", "yaw": 180.0},
			{"at": [0.0, 0.0, 10.0], "classname": "info_player_teamspawn", "targetname": "", "team": "any", "yaw": 90.0}],
		"control_points": [{"id": 1, "index": 1, "name": "Mid", "order": 0, "origin": [5.0, 0.0, 5.0], "position": [5.0, 0.0, 5.0], "owner": "", "radius": 3.0}],
		"volumes": [{"brushes": _locker_brush(Vector3(-20.0, 1.0, 0.0), Vector3(1.0, 1.0, 1.0)), "classname": "func_regenerate", "entity": 40, "team": 2, "kind": "regenerate"}],
		"entities": [{"classname": "info_target", "entity": 41, "origin": [0.0, 0.0, -20.0], "keys": {}}]}


func _run() -> void:
	if not EditWorld.available():
		print("gs-spawn is not linked: skipped")
		get_tree().quit(0)
		return
	DirAccess.make_dir_recursive_absolute(ROOT + "/worlds/t1")
	_world_path = ROOT + "/worlds/t1/t1.json"
	var f := FileAccess.open(_world_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(fixture(), "\t"))
	f.close()
	DirAccess.remove_absolute(ROOT + "/worlds/t1/t1.edits.json")
	_pick_math()
	var ed := _open()
	_pick(ed)
	_edits(ed)
	_history(ed)
	_keys(ed)
	_check_overlay(ed)
	await _panel(ed)
	_export(ed)
	ed.queue_free()
	await get_tree().process_frame
	_mode()
	_finish()


func _open() -> Node3D:
	var ed := EditWorld.new()
	add_child(ed)
	_check(ed.open(ROOT + "/worlds/none.json") != "" and not ed.is_open(), "a missing world json does not open")
	_check(ed.open(_world_path).is_empty() and ed.is_open(), "the fixture world opens")
	var s: Dictionary = ed.summary()
	var c: Dictionary = s["counts"]
	_check(int(c["spawns"]) == 3 and int(c["control_points"]) == 1 and int(c["volumes"]) == 1 and int(c["entities"]) == 1, "the counts are the world's lists")
	_check(ed.map_id == "t1" and ed.view != null, "the map id is the file name and the gizmos are built")
	return ed


func _pick_math() -> void:
	_check(is_equal_approx(Pick.ray_distance(Vector3.ZERO, Vector3.FORWARD, Vector3(1, 0, -5)), 1.0), "a point beside the ray measures sideways")
	var box := AABB(Vector3(-1, -1, -6), Vector3(2, 2, 2))
	_check(is_equal_approx(Pick.ray_box(Vector3.ZERO, Vector3.FORWARD, box), 4.0), "a ray enters a box at its near face")
	_check(Pick.ray_box(Vector3.ZERO, Vector3.BACK, box) < 0.0 and Pick.ray_box(Vector3(0, 0, -5), Vector3.FORWARD, box) == 0.0, "a ray away misses; a ray from inside starts at 0")


func _pick(ed: Node3D) -> void:
	_check(ed.click(Vector3(10, 10, 0), Vector3.DOWN) == "spawns#1", "a ray down onto a spawn picks it")
	_check(ed.click(Vector3(5, 10, 5), Vector3.DOWN) == "control_points#0", "a ray down onto a control point picks it")
	_check(ed.click(Vector3(-20, 10, 0), Vector3.DOWN) == "volumes#0", "a ray into a locker box picks the volume")
	_check(ed.click(Vector3(0, 10, -20), Vector3.DOWN) == "entities#0", "a ray onto an entity picks it")
	_check(ed.click(Vector3(0, 0.9, 30), Vector3.FORWARD) == "spawns#2", "of two spawns in line the nearer wins")
	_check(ed.click(Vector3(50, 10, 50), Vector3.DOWN) == "" and ed.sel_key == "", "a ray at nothing clears the selection")


func _edits(ed: Node3D) -> void:
	var key: String = ed.place("spawn", Vector3(3, 0, 3), Vector3(1, 0, 0))
	var it: Dictionary = ed.selected_item()
	var r := deg_to_rad(float(it.get("yaw", 0.0)))
	_check(key == "spawns+1" and ed.sel_key == key, "a placed spawn is added and selected")
	_check(str(ed.summary()["status"]).begins_with("added spawn ") and str(ed.summary()["status"]).ends_with(", new)") and not str(ed.summary()["status"]).contains("+"), "the status names the new spawn, not its raw key: " + str(ed.summary()["status"]))
	_check(ed.marker != null and ed.marker.visible and ed.marker.position.is_equal_approx(Vector3(3, 0, 3)), "the selection marker stands on the placed spawn")
	_check(Vector3(-sin(r), 0.0, -cos(r)).is_equal_approx(Vector3(1, 0, 0)), "a placed spawn faces the way the player looked")
	ed.toggle_tag(0)
	ed.toggle_tag(2)
	_check(Array(ed.selected_item().get("modes", [])) == ["ffa", "gungame"], "tags 1 and 3 tag the spawn ffa and gungame")
	ed.toggle_tag(0)
	_check(Array(ed.selected_item().get("modes", [])) == ["gungame"], "tag 1 again takes ffa off")
	ed.clear_tags()
	_check(not ed.selected_item().has("modes"), "clearing the tags erases the field (every mode)")
	_check(not ed.toggle_tag(40), "a tag past the list is refused")
	ed.cycle_team()
	_check(str(ed.selected_item()["team"]) == "red", "T moves a spawn from any to red")
	ed.turn(15.0)
	_check(is_equal_approx(float(ed.selected_item()["yaw"]), 285.0), "Q turns a spawn 15 degrees")
	ed.nudge(Vector3(0, 0.5, 0))
	_check(is_equal_approx(float((ed.selected_item()["at"] as Array)[1]), 0.5), "a nudge moves the spawn")
	ed.select("control_points", "control_points#0")
	ed.resize(1)
	_check(is_equal_approx(float(ed.selected_item()["radius"]), 3.5), "] grows a control point's radius")
	ed.cycle_team()
	_check(str(ed.selected_item()["owner"]) == "red", "T gives a control point an owner")
	ed.select("volumes", "volumes#0")
	ed.resize(1)
	var doc_script: Script = load(EditWorld.DOC_SCRIPT)
	var box: AABB = doc_script.call(&"bounds_of", ed.selected_item())
	_check(box.size.is_equal_approx(Vector3(2.5, 2.5, 2.5)) and box.get_center().is_equal_approx(Vector3(-20, 1, 0)), "] scales a volume about its centre")
	ed.cycle_team()
	_check(int(ed.selected_item()["team"]) == 3, "T moves a red locker to blue")
	ed.select("spawns", "spawns#0")
	ed.toggle_disabled()
	_check(bool(ed.selected_item().get("disabled", false)), "X disables a spawn")
	ed.toggle_disabled()
	_check(not ed.selected_item().has("disabled"), "X again erases the field the file never had")
	ed.move_to(Vector3(1, 0, 1))
	_check(Array(ed.selected_item()["at"]) == [1.0, 0.0, 1.0], "M moves a spawn")


func _history(ed: Node3D) -> void:
	var key: String = ed.place("entity", Vector3(2, 0, 2))
	var undo_before := int(ed.summary()["undo"])
	ed.remove_selected()
	_check(ed.sel_key == "" and int(ed.summary()["counts"]["entities"]) == 1, "Del removes the selected entity")
	ed.undo()
	_check(int(ed.summary()["counts"]["entities"]) == 2, "undo brings it back")
	ed.select("entities", key)
	ed.undo()
	_check(ed.sel_key == "" and int(ed.summary()["counts"]["entities"]) == 1, "undoing the add clears a selection that no longer exists")
	ed.redo()
	_check(int(ed.summary()["counts"]["entities"]) == 2 and int(ed.summary()["undo"]) == undo_before, "redo adds it again")
	ed.redo()
	_check(int(ed.summary()["counts"]["entities"]) == 1 and int(ed.summary()["redo"]) == 0, "redo replays the removal")
	_check(not ed.redo() and ed.status == "nothing to redo", "redo past the end is refused with a status")
	ed.undo()
	ed.undo()


func _keys(ed: Node3D) -> void:
	ed.select("spawns", "spawns#2")
	ed.handle_key(_key(KEY_1))
	_check(Array(ed.selected_item().get("modes", [])) == ["ffa"], "key 1 tags the selected spawn ffa")
	ed.handle_key(_key(KEY_Z, false, true))
	_check(not ed.selected_item().has("modes"), "Ctrl+Z undoes the tag")
	ed.handle_key(_key(KEY_Z, true, true))
	_check(Array(ed.selected_item().get("modes", [])) == ["ffa"], "Ctrl+Shift+Z redoes it")
	ed.handle_key(_key(KEY_Q))
	_check(is_equal_approx(float(ed.selected_item()["yaw"]), 105.0), "Q turns the spawn")
	var help: bool = ed.help_shown
	ed.handle_key(_key(KEY_H))
	_check(ed.help_shown != help, "H toggles the key list")
	_check(not ed.handle_key(_key(KEY_J)), "a key the editor does not use is left to the game")


func _check_overlay(ed: Node3D) -> void:
	ed.check_ray_fn = func(_a: Vector3, _b: Vector3) -> bool: return false
	ed.help_shown = true
	ed.handle_key(_key(KEY_V))
	_check(not ed.help_shown, "V folds the key list away so the findings fit")
	var findings: Array = ed.check.get("findings", [])
	_check(ed.check_on and not findings.is_empty(), "V turns the check on; a 4-spawn map has findings")
	var rules: Dictionary = ed.summary()["rules"]
	_check(rules.size() > 0 and ed.summary().has("findings"), "the summary counts findings by rule")
	ed.handle_key(_key(KEY_PERIOD))
	_check(ed.check_mode == "ffa", ". checks the next mode")
	ed.handle_key(_key(KEY_COMMA))
	_check(ed.check_mode == "", ", goes back to every mode")
	ed.handle_key(_key(KEY_V))
	_check(not ed.check_on and ed.check.is_empty(), "V again turns it off")


func _panel(ed: Node3D) -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := EditPanel.new()
	layer.add_child(panel)
	panel.attach(ed)
	# the headless window is tiny: give the panel its 1080p height
	panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	panel.size = Vector2(panel.width, 1048.0)
	ed.select("spawns", "spawns#2")
	_check(panel.label("title").text.begins_with("WORLD EDIT  t1") and panel.label("title").text.ends_with("*"), "the panel names the map and marks unsaved changes")
	_check(panel.label("tags").text.replace(" ", " ").contains("1 ffa [on]"), "the panel shows the spawn's tags with their keys")
	_check(panel.label("selected").text.contains("spawn 3 ("), "the panel describes the selection")
	_check(panel.label("history").text.begins_with("undo steps ") and not panel.label("history").text.contains("%"), "the history line is formatted")
	ed.help_shown = true
	ed.changed.emit()
	await _frames(3)
	var check_off: int = panel.fitted_font_size()
	ed.select("spawns", "")
	await _frames(3)
	_check(panel.fitted_font_size() == check_off, "selecting nothing keeps the text size (%d, %d)" % [check_off, panel.fitted_font_size()])
	ed.select("spawns", "spawns#2")
	await _frames(3)
	ed.set_check(true)
	ed.changed.emit()
	await _frames(3)
	var folded: int = panel.fitted_font_size()
	_check(check_off == folded, "turning the check on (V) keeps the text size (%d, %d)" % [check_off, folded])
	ed.help_shown = true
	ed.changed.emit()
	await _frames(3)
	var unfolded: int = panel.fitted_font_size()
	print("panel fit: keys folded %d px, keys shown %d px, panel %s, card %s" % [folded, unfolded, panel.size, panel._card.get_combined_minimum_size()])
	_check(panel.font_size + 4 >= 20 and panel.label("title").get_theme_font_size(&"font_size") == panel.fitted_font_size() + 4, "titles are readable at 1080p and 4 px over the fitted body")
	_check(folded == unfolded, "hiding the keys (H) keeps the text size (%d, %d)" % [folded, unfolded])
	var rows: String = panel.findings_text()
	_check(not rows.is_empty() and rows.split("\n")[0].begins_with("\u2022 "), "each finding is its own bulleted row (%s)" % rows.get_slice("\n", 0))
	var ex: Variant = ed.view.get(&"_exclude") if ed.view != null else null
	_check(not ed.view.has_method(&"set_screen_exclude") or (ex is Array and (ex as Array).size() == 1), "the panel tells the view where it is, so no label is drawn under it")
	_check(panel._card.get_combined_minimum_size().y <= panel.size.y or unfolded == panel.min_font_size, "the card fits the panel unless it is at min_font_size")
	_check(panel.fitted_font_size() >= panel.min_font_size and panel.fitted_font_size() <= panel.font_size, "the panel fits its text between min_font_size and font_size")
	layer.queue_free()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _export(ed: Node3D) -> void:
	var edits := ROOT + "/worlds/t1/t1.edits.json"
	var out: Dictionary = ed.export_edits()
	_check(bool(out["ok"]) and out["path"] == edits and FileAccess.file_exists(edits), "Ctrl+S writes the edits file beside the world")
	var ops := int(out["ops"])
	_check(ops > 0, "the edits file holds this session's changes")
	var again := EditWorld.new()
	add_child(again)
	_check(again.open(_world_path).is_empty(), "the world reopens with its edits file")
	_check(int(again.summary()["counts"]["spawns"]) == 4 and int(again.summary()["edits"]) == 0, "the reopened editor shows the edited world, with no changes of its own")
	again.select("spawns", "spawns#1")
	again.cycle_team()
	var merged: Dictionary = again.export_edits()
	_check(bool(merged["ok"]) and int(merged["ops"]) == ops + 1, "a second session's export keeps the earlier edits first")
	var replaced: Dictionary = again.export_edits(true)
	_check(bool(replaced["ok"]) and int(replaced["ops"]) < ops + 1, "Ctrl+Shift+S replaces the file with what differs from the json")
	again.queue_free()
	# the json moves under the edits: the ops no longer find their items
	var world := fixture()
	(world["spawns"] as Array).clear()
	var f := FileAccess.open(_world_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(world))
	f.close()
	var stale := EditWorld.new()
	add_child(stale)
	var err: String = stale.open(_world_path)
	_check(not err.is_empty() and not stale.is_open(), "a world the edits file no longer applies to is refused loudly")
	stale.queue_free()
	DirAccess.remove_absolute(edits)
	f = FileAccess.open(_world_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(fixture()))
	f.close()


func _mode() -> void:
	var world := Node3D.new()
	add_child(world)
	var cam := Camera3D.new()
	world.add_child(cam)
	var mode := GSGameMapEditMode.new()
	add_child(mode)
	mode.world = world
	mode.camera_fn = func() -> Camera3D: return cam
	mode.map_id_fn = func() -> String: return "t1"
	mode.world_doc_fn = func() -> String: return _world_path
	var permit := [false]
	mode.world_permit_fn = func() -> bool: return permit[0]
	_check(mode.start_world().error.code == GSError.CODE_FORBIDDEN and not mode.is_world_active(), "the world editor needs the permit")
	permit[0] = true
	var started := mode.start_world()
	_check(started.ok and mode.is_world_active() and mode.world_panel != null, "with the permit it opens with its panel")
	mode._unhandled_key_input(_key(KEY_F9, true))
	_check(not mode.is_world_active(), "Shift+F9 closes it")
	mode._unhandled_key_input(_key(KEY_F9, true))
	_check(mode.is_world_active() and mode.world_editor.get_parent() == world, "Shift+F9 opens it again under the world")
	mode.stop_world()
	mode.world_doc_fn = func() -> String: return ROOT + "/worlds/none.json"
	_check(not mode.start_world().ok and mode.world_editor == null, "a world json that does not open leaves the editor off")
	mode.queue_free()
	world.queue_free()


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

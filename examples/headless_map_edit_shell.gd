extends Node

## The map editor window (gs_game_map_edit_shell.gd) over a provider that lives only here: tabs, list filters, picking, handles, grid snap, multi-select, one undo step per action, properties, files and keys. The last check reads the editor's own sources and fails on a colour that is not a theme token.

const CHECKS := 61
const Shell := preload("res://addons/gs_game/runtime/gs_game_map_edit_shell.gd")
const Provider := preload("res://addons/gs_game/runtime/gs_game_map_edit_provider.gd")
const Look := preload("res://addons/gs_game/runtime/gs_game_map_edit_look.gd")
const Points := preload("res://addons/gs_game/runtime/gs_game_map_edit_points.gd")
const RUNTIME := "res://addons/gs_game/runtime"

var _passed := 0
var _failures := PackedStringArray()


## Boxes in a dictionary, with a snapshot per write: the smallest provider that can do everything.
class Boxes extends Provider:
	var objects: Dictionary = {}
	var past: Array[Dictionary] = []
	var future: Array[Dictionary] = []
	var saved: Dictionary = {}
	var made := 0
	var refuse := ""
	var context_seen: Dictionary = {}
	var areas := false
	var key := "boxes"

	func _init(tab: String = "boxes") -> void:
		key = tab
		objects = {
			"a": {"pos": Vector3(0, 0, -5), "yaw": 0.0, "size": Vector3.ONE, "kind": "start", "team": "1"},
			"b": {"pos": Vector3(0, 0, -9), "yaw": 0.0, "size": Vector3.ONE, "kind": "finish", "team": "2"},
			"c": {"pos": Vector3(20, 0, -9), "yaw": 0.0, "size": Vector3.ONE, "kind": "start", "team": "2"}}
		saved = objects.duplicate(true)

	func id() -> String:
		return key

	func refuse_reason() -> String:
		return refuse

	func attach(with: Dictionary) -> void:
		context_seen = with

	func draws_area(_kind: String) -> bool:
		return areas

	func kinds() -> Array[Dictionary]:
		return [{"id": "start", "label": "Start"}, {"id": "finish", "label": "Finish"}]

	func rows() -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		for k: String in objects:
			out.append({"id": k, "name": "box " + k, "kind": objects[k]["kind"], "team": objects[k]["team"], "pos": objects[k]["pos"], "disabled": false, "tag": "tag " + k})
		return out

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func placement(object_id: String) -> Dictionary:
		if not objects.has(object_id):
			return {}
		var o: Dictionary = objects[object_id]
		return {"pos": o["pos"], "yaw": o["yaw"], "size": o["size"], "turns": true, "resizes": true}

	@warning_ignore("native_method_override")
	@warning_ignore("native_method_override")
	func outline(object_id: String) -> AABB:
		var s: Vector3 = objects[object_id]["size"]
		return AABB(Vector3(-s.x * 0.5, 0.0, -s.z * 0.5), s)

	func _write(do: Callable) -> void:
		past.append(objects.duplicate(true))
		future.clear()
		do.call()
		changed.emit()

	func place(object_id: String, to: Dictionary) -> bool:
		_write(func() -> void: (objects[object_id] as Dictionary).merge(to, true))
		return true

	func create(kind: String, pos: Vector3, _facing: Vector3) -> String:
		made += 1
		var fresh := "new%d" % made
		_write(func() -> void: objects[fresh] = {"pos": pos, "yaw": 0.0, "size": Vector3.ONE, "kind": kind, "team": ""})
		return fresh

	func duplicate_object(object_id: String, pos: Vector3) -> String:
		return create(str(objects[object_id]["kind"]), pos, Vector3.FORWARD)

	func remove(object_id: String) -> bool:
		_write(func() -> void: objects.erase(object_id))
		return true

	func properties(object_id: String) -> Array[Dictionary]:
		return [{"key": "team", "label": "Team", "type": TYPE_TEXT, "value": objects[object_id]["team"]}]

	func set_property(object_id: String, property: String, value: Variant) -> bool:
		_write(func() -> void: objects[object_id][property] = value)
		return true

	func undo() -> bool:
		return _swap(past, future)

	func redo() -> bool:
		return _swap(future, past)

	func _swap(from: Array[Dictionary], to: Array[Dictionary]) -> bool:
		if from.is_empty():
			return false
		to.append(objects)
		objects = from.pop_back()
		changed.emit()
		return true

	func undo_count() -> int:
		return past.size()

	func redo_count() -> int:
		return future.size()

	func dirty() -> bool:
		return objects != saved

	func save() -> String:
		saved = objects.duplicate(true)
		return ""

	func revert() -> String:
		objects = saved.duplicate(true)
		past.clear()
		future.clear()
		changed.emit()
		return ""

	func export_text() -> String:
		return ",".join(PackedStringArray(objects.keys()))

	func import_text(text: String) -> String:
		if not text.begins_with("a"):
			return "not boxes"
		_write(func() -> void: objects = {"a": objects["a"]})
		return ""


func _ready() -> void:
	GSLog.print_to_stdout = false
	GSLog.mirror_to_engine = false
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failures.append(what)


func _key(code: Key, ctrl: bool = false, shift: bool = false) -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.ctrl_pressed = ctrl
	e.shift_pressed = shift
	e.pressed = true
	return e


func _run() -> void:
	# Headless starts at 64 x 64, where the handles would cover the whole view.
	get_window().size = Vector2i(1280, 720)
	var world := Node3D.new()
	add_child(world)
	var cam := Camera3D.new()
	world.add_child(cam)
	cam.position = Vector3(0, 0.5, 0)
	cam.make_current()
	var shell := Shell.new()
	shell.camera = cam
	shell.map_id = "test_map"
	shell.ray_fn = func(_from: Vector3, _dir: Vector3) -> Dictionary: return {"position": Vector3(3.1, 0.07, -4.1), "normal": Vector3.UP}
	var pointer: Array[bool] = []
	shell.pointer_mode_changed.connect(func(on: bool) -> void: pointer.append(on))
	shell.model.offers.append({"id": "later", "title": "Later"})
	var client := GSGameClient.new()
	client.capture_pointer = false
	client.use_gate = false
	add_child(client)
	add_child(shell)
	var boxes := Boxes.new()
	shell.model.add(boxes, {"map_id": "test_map"})
	await get_tree().process_frame
	_check(pointer == [true] and not shell.looking and shell.list_dock.visible and shell.is_in_group(&"gs_pointer_modal"), "the window opens on the cursor with its panels")
	_check(client.is_input_blocked(), "a client that was never set up still holds the player for it")
	shell.set_looking(true)
	_check(shell.mouse_filter == Control.MOUSE_FILTER_IGNORE and not client.is_input_blocked(), "walking passes the mouse through and gives the player back")
	shell.set_flying(true)
	_check(client.is_input_blocked(), "flying holds the player")
	shell.set_flying(false)
	shell.set_looking(false)
	_check(shell.mouse_filter == Control.MOUSE_FILTER_STOP, "the cursor takes the mouse back")
	_tabs(shell, boxes)
	_list(shell)
	_select(shell, cam)
	_actions(shell, boxes)
	_drags(shell, boxes, cam)
	_keys(shell, boxes)
	_files(shell, boxes)
	_look(shell)
	await _aim(shell, boxes)
	shell.queue_free()
	client.queue_free()
	await get_tree().process_frame
	await _mode(world, cam)
	_colours()
	_finish()


## Aim mode: the cursor is opt-in, picking an item gives the view back, and a box takes two clicks.
func _aim(shell: Shell, boxes: Boxes) -> void:
	var m := shell.model
	shell.set_looking(false)
	boxes.areas = true
	m.set_brush("finish")
	await get_tree().process_frame
	_check(shell.looking, "picking an item leaves the cursor for the view")
	var spots: Array[Vector3] = [Vector3(2, 0, -6)]
	var before_ray := shell.ray_fn
	shell.ray_fn = func(_from: Vector3, _dir: Vector3) -> Dictionary: return {"position": spots[0], "normal": Vector3.UP}
	var count := boxes.objects.size()
	var steps := boxes.undo_count()
	shell.aim_press()
	_check(boxes.objects.size() == count, "the first click of a box places nothing yet")
	spots[0] = Vector3(6, 0, -10)
	shell.aim_press()
	var made: Dictionary = boxes.objects.get(m.primary(), {})
	_check(boxes.objects.size() == count + 1 and (made.get("pos", Vector3.INF) as Vector3).is_equal_approx(Vector3(4, 0, -8)), "the second click places the box between the corners")
	var box_size: Vector3 = made.get("size", Vector3.ZERO)
	_check(is_equal_approx(box_size.x, 4.0) and is_equal_approx(box_size.z, 4.0) and box_size.y >= 3.0, "with their width and a standing height")
	_check(boxes.undo_count() > steps and m.brush == "finish", "and the item stays armed for the next one")
	m.undo()
	var walker := shell.camera
	shell.set_looking(true)
	shell.set_flying(true)
	_check(shell.flying and shell.camera != walker and shell.camera.is_current() and shell.is_pointer_mode(), "flying takes a camera of its own and holds the player")
	shell.turn_fly(Vector2(100, 0))
	_check(not is_equal_approx(shell.camera.global_rotation.y, walker.global_rotation.y), "the mouse turns it")
	shell.set_flying(false)
	_check(shell.camera == walker and walker.is_current() and not shell.is_pointer_mode(), "walking gives the view back")
	shell.set_looking(false)
	_check(m.brush.is_empty(), "the cursor comes back with nothing armed")
	shell.ray_fn = before_ray
	boxes.areas = false


func _tabs(shell: Shell, boxes: Boxes) -> void:
	var gone := Node3D.new()
	var points: Array[Provider] = [Points.new(gone), Points.new(gone, Points.WEAPONS), Points.new(gone, Points.ZONES)]
	gone.free()
	_check(points.all(func(p: Provider) -> bool: return p.kinds().is_empty()), "a tab whose editor went with the match offers nothing")
	var asked: Array[String] = []
	shell.model.tab_wanted.connect(func(tab: String) -> void: asked.append(tab))
	_check(not shell.model.open_tab("later") and asked == ["later"], "an offered tab is asked for")
	_check(shell.model.open_tab("boxes") and shell.model.active == boxes and shell.model.total() == 3, "a loaded tab opens with its objects")
	_check(str(boxes.context_seen.get("map_id")) == "test_map", "the provider gets its context")


func _list(shell: Shell) -> void:
	var m := shell.model
	m.search = "BOX finish"
	_check(m.rows().size() == 1 and str(m.rows()[0]["id"]) == "b", "the search wants every word, in any case")
	m.search = ""
	m.kind_filter = "start"
	m.team_filter = "2"
	_check(m.rows().size() == 1 and str(m.rows()[0]["id"]) == "c", "the kind and team filters combine")
	m.kind_filter = ""
	m.team_filter = ""
	_check(m.values_of("kind") == PackedStringArray(["finish", "start"]), "the filters offer the kinds there are")


func _select(shell: Shell, cam: Camera3D) -> void:
	var m := shell.model
	var at := cam.unproject_position(Vector3(0, 0.5, -5))
	_click(shell, at)
	_check(m.primary() == "a", "a click takes the nearest object under it")
	_click(shell, at)
	_check(m.primary() == "b", "a second click takes the one behind it")
	_click(shell, at)
	_check(m.primary() == "a", "and a third comes round again")
	m.select(PackedStringArray(["c"]))
	_click(shell, at, true)
	_check(m.selection.size() == 2 and m.primary() == "a", "Shift adds to the selection")
	_click(shell, at, true)
	_check(m.selection == PackedStringArray(["c"]), "and takes out of it")
	var far := Vector2(shell.size.x * 0.5, 4.0)
	_click(shell, far)
	_check(m.selection.is_empty(), "a click on nothing clears it")
	shell.press(far)
	shell.drag_to(Vector2(shell.size.x * 0.4, shell.size.y))
	shell.drag_to(Vector2(shell.size.x * 0.4, shell.size.y))
	shell.release(Vector2(shell.size.x * 0.6, shell.size.y))
	_check(m.selection.size() == 2 and not m.selection.has("c"), "a box takes what is inside it")
	_check(m.active.undo_count() == 0, "clicks on the handles write nothing")


func _click(shell: Shell, at: Vector2, adding: bool = false) -> void:
	shell.press(at, adding)
	shell.release(at, adding)


func _actions(shell: Shell, boxes: Boxes) -> void:
	var m := shell.model
	m.select(PackedStringArray(["a", "b"]))
	m.move_by(Vector3(1, 0, 0))
	_check(boxes.undo_count() == 2 and _pos(boxes, "a").x == 1.0 and _pos(boxes, "b").x == 1.0, "a move takes the whole selection")
	m.undo()
	_check(boxes.undo_count() == 0 and _pos(boxes, "a").x == 0.0 and _pos(boxes, "b").x == 0.0, "and is one undo step")
	m.redo()
	_check(boxes.undo_count() == 2 and _pos(boxes, "b").x == 1.0, "and one redo step")
	m.undo()
	m.turn_by(90.0)
	_check(_pos(boxes, "a").distance_to(Vector3(4, 0, -9)) < 0.01 and is_equal_approx(float(boxes.objects["b"]["yaw"]), 90.0), "a turn goes round the last selected object")
	m.undo()
	m.set_property("team", "7")
	_check(str(boxes.objects["a"]["team"]) == "7" and str(boxes.objects["b"]["team"]) == "7", "a property is written to the whole selection")
	m.undo()
	m.duplicate_selected()
	_check(boxes.objects.size() == 5 and m.selection.size() == 2 and not m.selection.has("a"), "duplicating selects the copies")
	m.remove_selected()
	_check(boxes.objects.size() == 3 and m.selection.is_empty(), "delete removes them")
	m.undo()
	m.undo()
	_check(boxes.objects.size() == 3 and not m.any_dirty(), "undoing everything leaves nothing unsaved")
	m.set_brush("finish")
	_click(shell, Vector2(shell.size.x * 0.5, 4.0))
	var spot := _pos(boxes, m.primary())
	_check(boxes.objects.size() == 4 and spot.is_equal_approx(Vector3(3.0, 0.07, -4.0)), "the palette places on the ground, on the grid")
	m.set_brush("finish")
	_check(m.brush.is_empty(), "picking the entry again puts it away")
	m.undo()


func _pos(boxes: Boxes, object_id: String) -> Vector3:
	return (boxes.objects.get(object_id, {}) as Dictionary).get("pos", Vector3.INF)


func _drags(shell: Shell, boxes: Boxes, cam: Camera3D) -> void:
	var m := shell.model
	m.select(PackedStringArray(["a"]))
	var dir := Vector3.FORWARD
	shell.show_shapes()
	_check(shell.gizmo.tags.size() == m.rows().size() and str(shell.gizmo.tags[0]["text"]).begins_with("tag "), "every listed object is tagged in the world")
	var before := boxes.undo_count()
	_check(shell.drag.begin("move_x", cam.position, dir), "a handle can be taken")
	shell.drag.update(cam.position + Vector3(1.1, 0, 0), dir)
	shell.drag.update(cam.position + Vector3(2.1, 0, 0), dir)
	_check(_pos(boxes, "a").x == 0.0, "dragging only previews")
	shell.drag.finish()
	_check(is_equal_approx(_pos(boxes, "a").x, 2.0) and boxes.undo_count() == before + 1, "letting go writes once, on the grid")
	m.undo()
	shell.show_shapes()
	shell.drag.begin("size_x", cam.position, dir)
	shell.drag.update(cam.position + Vector3(0.5, 0, 0), dir)
	shell.drag.finish()
	_check((boxes.objects["a"]["size"] as Vector3).is_equal_approx(Vector3(2, 1, 1)), "a size handle grows both sides")
	m.undo()
	shell.show_shapes()
	shell.drag.begin("move_x", cam.position, dir)
	shell.drag.update(cam.position + Vector3(2, 0, 0), dir)
	shell.take_key(_key(KEY_ESCAPE))
	_check(not shell.drag.active() and _pos(boxes, "a").x == 0.0 and m.primary() == "a", "Escape ends a drag without writing")


func _keys(shell: Shell, boxes: Boxes) -> void:
	var m := shell.model
	shell.set_looking(true)
	m.select(PackedStringArray(["a"]))
	shell.take_key(_key(KEY_RIGHT))
	_check(is_equal_approx(_pos(boxes, "a").x, m.grid), "an arrow moves one grid step")
	_check(shell.bars.title_label.text.ends_with("*") and m.any_dirty(), "the title marks unsaved changes")
	shell.take_key(_key(KEY_Z, true))
	_check(_pos(boxes, "a").x == 0.0 and not shell.bars.title_label.text.ends_with("*"), "Ctrl+Z takes it back, and the mark with it")
	shell.take_key(_key(KEY_A, true))
	_check(m.selection.size() == 3, "Ctrl+A selects the list")
	_check(shell.take_key(_key(KEY_ESCAPE)) and m.selection.is_empty() and shell.looking, "Escape clears the selection first")
	var closes: Array[bool] = []
	var closing := func() -> void: closes.append(true)
	shell.close_wanted.connect(closing)
	_check(shell.take_key(_key(KEY_ESCAPE)) and not shell.looking and closes.is_empty(), "then brings the cursor")
	_check(shell.take_key(_key(KEY_ESCAPE)) and closes.size() == 1, "then closes the editor, never reaching the game's menu")
	shell.close_wanted.disconnect(closing)
	shell.set_looking(true)


func _files(shell: Shell, boxes: Boxes) -> void:
	var m := shell.model
	m.select(PackedStringArray(["a"]))
	m.move_by(Vector3.RIGHT)
	_check(m.save() and not m.any_dirty(), "save clears the mark")
	m.move_by(Vector3.RIGHT)
	m.revert()
	_check(_pos(boxes, "a").x == 1.0 and not m.any_dirty(), "revert goes back to the save")
	var path := shell.export_active()
	_check(not path.is_empty() and shell.import_from(path) and boxes.objects.size() == 1, "an exported file loads again")
	_check(not m.import_text("junk") and boxes.objects.size() == 1, "a foreign file changes nothing")
	m.undo()


func _look(shell: Shell) -> void:
	shell.model.select(PackedStringArray(["a"]))
	_check(shell.list_dock.list.item_count > 0 and shell.inspector.fields.size() > 0 and shell.theme != null, "the list and the inspector draw from the built theme")


## The mode opens the window for another addon alone, and F9 closes it.
func _mode(world: Node3D, cam: Camera3D) -> void:
	var mode := GSGameMapEditMode.new()
	add_child(mode)
	mode.world = world
	mode.camera_fn = func() -> Camera3D: return cam
	mode.map_id_fn = func() -> String: return "test_map"
	var zones := Boxes.new("zones")
	zones.refuse = "no"
	mode.register_provider(zones)
	var refused := not mode.start().ok and not mode.is_open()
	zones.refuse = ""
	_check(refused and mode.refuse_reason().is_empty() and mode.start().ok and mode.is_active() and mode.shell.model.active == zones, "a registered provider opens the editor alone, once it allows it")
	mode.shell.model.select(PackedStringArray(["a"]))
	mode.shell.model.move_by(Vector3.UP)
	var held := not bool(mode.close().value) and mode.is_open()
	_check(held and bool(mode.close().value) and not mode.is_open() and not mode.is_active(), "closing with unsaved changes asks for a second press")
	mode.queue_free()
	await get_tree().process_frame


func _colours() -> void:
	var literal := RegEx.create_from_string("Color8?\\(\\s*[\"0-9]|Color\\.(?!TRANSPARENT)[A-Z_]{2,}|Color\\.(html|hex)")
	var named := RegEx.create_from_string("(?:colour|series)\\(&\"(\\w+)\"")
	var tokens: Resource = Look.new().tokens
	var unknown := PackedStringArray()
	var found := PackedStringArray()
	for file in DirAccess.get_files_at(RUNTIME):
		if not file.begins_with("gs_game_map_edit") or not file.ends_with(".gd"):
			continue
		var lines := FileAccess.get_file_as_string(RUNTIME.path_join(file)).split("\n")
		for i in lines.size():
			if literal.search(lines[i]) != null:
				found.append("%s:%d" % [file, i + 1])
			for hit in named.search_all(lines[i]):
				if tokens != null and not tokens.get(hit.get_string(1)) is Color:
					unknown.append(hit.get_string(1))
	_check(unknown.is_empty(), "every token the editor names is a colour of the theme, not %s" % ", ".join(unknown))
	_check(found.is_empty(), "every editor colour is a theme token, not %s" % ", ".join(found))


func _finish() -> void:
	print("%d passed, %d failed" % [_passed, _failures.size()])
	for f in _failures:
		print("  FAILED: ", f)
	if _passed + _failures.size() != CHECKS:
		print("ERROR: %d checks ran, expected %d" % [_passed + _failures.size(), CHECKS])
		get_tree().quit(1)
		return
	get_tree().quit(1 if not _failures.is_empty() else 0)

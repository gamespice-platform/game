extends Control

## The one map editor window: header, object list and palette, the world with its handles, the inspector and the status bar. It edits through providers (gs_game_map_edit_provider.gd), one per tab, and knows no kind of object itself. The mode (gs_game_map_edit_mode.gd) opens it and adds the tabs.

const Look := preload("gs_game_map_edit_look.gd")
const Model := preload("gs_game_map_edit_model.gd")
const Gizmo := preload("gs_game_map_edit_gizmo.gd")
const Drag := preload("gs_game_map_edit_drag.gd")
const Bars := preload("gs_game_map_edit_bars.gd")
const Files := preload("gs_game_map_edit_files.gd")
const ListDock := preload("gs_game_map_edit_list.gd")
const Inspector := preload("gs_game_map_edit_inspector.gd")
const LEFT_WIDTH := 270.0
const RIGHT_WIDTH := 300.0
## Pixels the mouse moves before a press is a drag.
const DRAG_START := 5.0
## The outline under the mouse is looked up at most this often.
const HOVER_MS := 50
const ARROWS: Dictionary[int, Vector3] = {KEY_LEFT: Vector3.LEFT, KEY_RIGHT: Vector3.RIGHT, KEY_UP: Vector3.FORWARD, KEY_DOWN: Vector3.BACK,
	KEY_PAGEUP: Vector3.UP, KEY_PAGEDOWN: Vector3.DOWN}

## GSGameClient holds the pointer while this is on (the `gs_pointer_modal` group).
signal pointer_mode_changed(on: bool)
signal close_wanted
## The Checks button: the mode shows or hides the world panel.
signal details_wanted(on: bool)

var model := Model.new()
var look := Look.new()
var gizmo: Gizmo = null
var drag := Drag.new()
var bars: Bars = null
var list_dock: ListDock = null
var inspector: Inspector = null
## Metres a second in fly mode; Shift multiplies by [constant FLY_BOOST].
const FLY_SPEED := 8.0
const FLY_BOOST := 3.0
const FLY_TURN := 0.0025
## Held to fly: forward, back, left, right, up, down, fast.
const FLY_KEYS: Array[Key] = [KEY_W, KEY_S, KEY_A, KEY_D, KEY_SPACE, KEY_C, KEY_SHIFT]

## Flying: a camera of the editor's own, the player held where they stand.
var flying := false
var _fly: Camera3D = null
var _home: Camera3D = null
var camera: Camera3D = null
## Callable(from, dir) -> {position, normal} or {}.
var ray_fn: Callable = Callable()
var map_id := ""
## False leaves the mouse alone (a 2D game has a free one).
var frees_pointer := true
## Aim mode, how a 3D editor opens: the mouse is captured, the player walks and looks, and a left click acts at the crosshair. Off is cursor mode (Tab + right-click), for the panels and the handles; a right click on the view goes back.
var looking := false

var _press := Vector2.INF
var _pressed_id := ""
var _was_primary := false
var _boxing := false
var _status := ""
var _keys_shown := true
var _built_height := 0.0
var _cursor := Vector2.ZERO
var _hovered_at := 0
var _mode_before := Input.MOUSE_MODE_VISIBLE
## The first corner of a box being drawn, or null.
var _corner: Variant = null
var _docks: Array[Control] = []
var _looking_since := 0
## Keys the editor takes while the player walks; the rest stay the game's.
const AIM_KEYS: Array[int] = [KEY_ESCAPE, KEY_DELETE, KEY_BACKSPACE, KEY_Q, KEY_E, KEY_G, KEY_H, KEY_M]
## A browser takes a few frames to grant the pointer; after this a free pointer in aim mode was dropped by it (Escape).
const LOCK_GRACE_MS := 500


func _init() -> void:
	name = "MapEditShell"
	add_to_group(&"gs_pointer_modal")
	model.changed.connect(show_shapes)
	model.selection_changed.connect(show_shapes)
	model.status.connect(say)
	model.tool_changed.connect(_on_tool_changed)
	model.tab_changed.connect(_on_tool_changed)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_build()
	resized.connect(_on_resized)
	mouse_exited.connect(_clear_hover)
	if frees_pointer:
		_mode_before = Input.mouse_mode
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		pointer_mode_changed.emit(true)
		# Open on the cursor, so the panels are there to pick from.
		if not model.flat:
			say("right-click the view to walk; pick an item to place it")


## Escape is the editor's while it is open: gs-menu asks this so a freed pointer or Escape does not open the pause menu over it.
func owns_escape() -> bool:
	return true


func _process(delta: float) -> void:
	if flying and looking:
		_move_fly(delta)
	if looking and OS.has_feature("web") and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED \
			and Time.get_ticks_msec() - _looking_since > LOCK_GRACE_MS:
		set_looking(false)
	if (looking or _corner != null) and gizmo != null and gizmo.ready_camera():
		var at := size * 0.5 if looking else _cursor
		_hover(at, gizmo.ray_at(at))


func _exit_tree() -> void:
	_land()
	if frees_pointer:
		looking = false
		pointer_mode_changed.emit(false)
		Input.mouse_mode = _mode_before


func is_pointer_mode() -> bool:
	return frees_pointer and (not looking or flying)


## Leaves the player's view for a free camera that starts where it is, or comes back. Not in a flat (2D) game.
func set_flying(on: bool) -> void:
	if on == flying or model.flat or not frees_pointer or not gizmo.ready_camera():
		return
	if on:
		_home = camera
		_fly = Camera3D.new()
		for property: StringName in [&"fov", &"near", &"far", &"cull_mask", &"environment", &"attributes"]:
			_fly.set(property, _home.get(property))
		_home.get_viewport().add_child(_fly)
		var at := _home.global_transform
		_fly.global_transform = Transform3D(Basis.from_euler(Vector3(at.basis.get_euler().x, at.basis.get_euler().y, 0.0)), at.origin)
		_fly.make_current()
		camera = _fly
		gizmo.camera = _fly
		flying = true
	else:
		_land()
	# The player's input is off for as long as the editor holds the pointer, which flying does with the mouse captured.
	pointer_mode_changed.emit(is_pointer_mode())
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if looking else Input.MOUSE_MODE_VISIBLE
	say("flying: WASD, Space up, C down, Shift fast, V to walk" if flying else "walking: V to fly")


func _land() -> void:
	if not flying:
		return
	flying = false
	if is_instance_valid(_home):
		_home.make_current()
		camera = _home
		if gizmo != null:
			gizmo.camera = _home
	if is_instance_valid(_fly):
		_fly.queue_free()
	_fly = null


func _move_fly(delta: float) -> void:
	var held := func(code: Key) -> float: return 1.0 if Input.is_physical_key_pressed(code) else 0.0
	if Input.is_key_pressed(KEY_CTRL) or Input.is_key_pressed(KEY_META):
		return
	var way := Vector3(held.call(KEY_D) - held.call(KEY_A), 0.0, held.call(KEY_S) - held.call(KEY_W))
	var move: Vector3 = _fly.global_transform.basis * way + Vector3.UP * (held.call(KEY_SPACE) - held.call(KEY_C))
	if move.length_squared() > 0.0:
		_fly.global_position += move.normalized() * FLY_SPEED * (FLY_BOOST if Input.is_key_pressed(KEY_SHIFT) else 1.0) * delta


func turn_fly(by: Vector2) -> void:
	var at := _fly.global_rotation
	_fly.global_rotation = Vector3(clampf(at.x - by.y * FLY_TURN, -1.55, 1.55), at.y - by.x * FLY_TURN, 0.0)


# --- layout ---

func _on_resized() -> void:
	if absf(size.y - _built_height) > 40.0:
		_build.call_deferred()


## Builds every part for the window's height; the model keeps what is open and selected.
func _build() -> void:
	_built_height = size.y
	for child in get_children():
		child.free()
	theme = look.build(Look.unit_for(size.y))
	gizmo = Gizmo.new()
	gizmo.look = look
	gizmo.camera = camera
	gizmo.flat = model.flat
	gizmo.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(gizmo)
	drag.model = model
	drag.gizmo = gizmo
	drag.ray_fn = ray_fn
	drag.cancel()
	bars = Bars.new()
	bars.setup(look, model, map_id)
	bars.action.connect(run_action)
	bars.import_from.connect(import_from)
	var column := VBoxContainer.new()
	column.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override(&"separation", 0)
	add_child(column)
	column.add_child(bars.header)
	var middle := HBoxContainer.new()
	middle.mouse_filter = Control.MOUSE_FILTER_IGNORE
	middle.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(middle)
	_docks.clear()
	list_dock = ListDock.new()
	var left := _build_dock(middle, LEFT_WIDTH)
	left.add_child(list_dock)
	_docks.append(left)
	list_dock.setup(look, model)
	var gap := Control.new()
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	gap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	middle.add_child(gap)
	inspector = Inspector.new()
	var right := _build_dock(middle, RIGHT_WIDTH)
	right.add_child(inspector)
	_docks.append(right)
	inspector.setup(look, model)
	column.add_child(bars.footer)
	bars.hints.visible = _keys_shown
	bars.refresh()
	say(_status)
	_show_mode()
	show_shapes()


func _build_dock(parent: Control, width: float) -> PanelContainer:
	var dock := PanelContainer.new()
	dock.custom_minimum_size.x = look.px(width)
	dock.add_theme_stylebox_override(&"panel", look.dock())
	parent.add_child(dock)
	return dock


## The width the inspector takes on the right, for a panel that stands beside it.
func right_inset() -> float:
	return look.px(RIGHT_WIDTH + 8.0)


func top_inset() -> float:
	return look.px(48.0)


func say(text: String) -> void:
	_status = text
	if bars != null:
		bars.say(text)


# --- the world ---

func show_shapes() -> void:
	if gizmo == null or drag.active():
		return
	gizmo.shapes.clear()
	gizmo.tags.clear()
	for row in model.rows():
		if row.has("tag"):
			gizmo.tags.append({"pos": (row["pos"] as Vector3) + Vector3.UP * float(row.get("tag_lift", 2.0)), "text": row["tag"]})
	for object_id in model.selection:
		var shape := _shape_of(object_id)
		if not shape.is_empty():
			shape["primary"] = object_id == model.primary()
			gizmo.shapes.append(shape)
	_clear_hover()


func _shape_of(object_id: String) -> Dictionary:
	var spot := model.active.placement(object_id) if model.active != null else {}
	if spot.is_empty():
		return {}
	var extent: Vector3 = spot.get("size", Vector3.ZERO)
	return {"pos": spot["pos"], "yaw": float(spot.get("yaw", 0.0)), "box": model.active.outline(object_id), "primary": false,
		"turns": bool(spot.get("turns", false)), "resizes": bool(spot.get("resizes", false)), "size": extent}


func _clear_hover() -> void:
	gizmo.hover_shape = {}
	gizmo.hover_text = ""
	gizmo.hot = ""
	gizmo.queue_redraw()


func _gui_input(event: InputEvent) -> void:
	var click := event as InputEventMouseButton
	if click != null:
		_cursor = click.position
		if click.button_index == MOUSE_BUTTON_LEFT and gizmo.ready_camera():
			if click.pressed:
				press(click.position, click.shift_pressed or click.ctrl_pressed)
			else:
				release(click.position, click.shift_pressed or click.ctrl_pressed)
			accept_event()
		elif click.button_index == MOUSE_BUTTON_RIGHT and click.pressed and frees_pointer:
			if _corner != null:
				_drop_corner()
			else:
				set_looking(true)
			accept_event()
		return
	var motion := event as InputEventMouseMotion
	if motion != null and gizmo.ready_camera():
		_cursor = motion.position
		drag_to(motion.position)


## Aim mode's mouse and keys arrive here (a captured mouse reaches no control), and so does Tab, which would otherwise hold up the scoreboard.
func _input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null:
		if key.keycode == KEY_TAB:
			get_viewport().set_input_as_handled()
		elif looking and key.physical_keycode == KEY_V and not key.is_command_or_control_pressed():
			if key.pressed and not key.echo:
				set_flying(not flying)
			get_viewport().set_input_as_handled()
		elif flying and looking and key.physical_keycode in FLY_KEYS and not key.is_command_or_control_pressed():
			get_viewport().set_input_as_handled()
		elif looking and key.pressed and (key.is_command_or_control_pressed() and key.keycode in [KEY_Z, KEY_Y, KEY_S] or key.keycode in AIM_KEYS):
			if take_key(key):
				get_viewport().set_input_as_handled()
		return
	var motion := event as InputEventMouseMotion
	if motion != null and flying and looking:
		turn_fly(motion.relative)
		get_viewport().set_input_as_handled()
		return
	var click := event as InputEventMouseButton
	if click == null or not looking or click.button_index not in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		return
	get_viewport().set_input_as_handled()
	if not click.pressed:
		return
	match click.button_index:
		MOUSE_BUTTON_LEFT:
			aim_press(click.shift_pressed or click.ctrl_pressed)
		MOUSE_BUTTON_RIGHT:
			if Input.is_key_pressed(KEY_TAB):
				set_looking(false)
			elif _corner != null or not model.brush.is_empty() or not model.selection.is_empty():
				_step_back()
		MOUSE_BUTTON_WHEEL_UP:
			cycle_brush(-1)
		MOUSE_BUTTON_WHEEL_DOWN:
			cycle_brush(1)


## A left click while walking: places the armed palette entry at the crosshair, or selects what is under it.
func aim_press(adding: bool = false) -> void:
	if not gizmo.ready_camera() or model.active == null:
		return
	var ray := gizmo.ray_at(size * 0.5)
	if not model.brush.is_empty():
		_place_brush(ray)
		return
	var found := model.pick(ray[0], ray[1])
	if adding and not found.is_empty():
		model.toggle(found)
	else:
		model.select(PackedStringArray() if found.is_empty() else PackedStringArray([found]))


func _place_brush(ray: Array[Vector3]) -> void:
	var hit := _hit(ray)
	if hit.is_empty():
		say("point at the ground to place it")
	elif not (model.active.has_method(&"draws_area") and bool(model.active.call(&"draws_area", model.brush))):
		model.create(hit["position"], _facing())
	elif _corner == null:
		_corner = hit["position"]
		say("first corner set: aim at the far corner and click; right-click cancels")
	else:
		model.create_area(_corner, hit["position"])
		_corner = null


func _drop_corner() -> void:
	_corner = null
	gizmo.hover_shape = {}
	gizmo.queue_redraw()
	say("")


## Arms the next or previous palette entry, so aim mode needs no cursor to choose what to place.
func cycle_brush(step: int) -> void:
	if model.active == null:
		return
	var ids: Array[String] = []
	for kind in model.active.kinds():
		ids.append(str(kind["id"]))
	if ids.is_empty():
		return
	var at := ids.find(model.brush)
	model.set_brush(ids[posmod(at + step, ids.size())] if at >= 0 else ids[0 if step > 0 else ids.size() - 1])


func _on_tool_changed() -> void:
	_corner = null
	if not model.brush.is_empty():
		say("placing %s: left-click where you aim" % model.brush)
		# Picked from a panel: give the view back so the next click is the placement. Deferred, past the click itself.
		if not looking and frees_pointer and not model.flat and is_inside_tree():
			set_looking.call_deferred(true)


func set_looking(on: bool) -> void:
	if on == looking or not frees_pointer:
		return
	looking = on
	_looking_since = Time.get_ticks_msec()
	_let_go()
	get_viewport().gui_release_focus()
	pointer_mode_changed.emit(not on or flying)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if on else Input.MOUSE_MODE_VISIBLE
	_show_mode()
	# The cursor is for the panels: nothing stays armed, so clicking any item (the last one too) arms it.
	if not on and not model.brush.is_empty():
		model.set_brush(model.brush)
	say("left-click places or selects at the crosshair, wheel picks what, V flies, hold Tab and right-click for the cursor" if on
		else "cursor: right-click the view to walk again")


func _show_mode() -> void:
	for dock in _docks:
		dock.visible = not looking
	# A full-rect STOP control eats captured mouse motion, so the walking player could not look around.
	mouse_filter = Control.MOUSE_FILTER_IGNORE if looking else Control.MOUSE_FILTER_STOP
	if gizmo != null:
		gizmo.crosshair = looking
		gizmo.queue_redraw()


func _let_go() -> void:
	drag.cancel()
	_boxing = false
	_press = Vector2.INF
	gizmo.marquee = Rect2()
	show_shapes()


## A press at [param at]: grabs a handle, places the armed palette entry, or starts a click, a drag or a box.
func press(at: Vector2, adding: bool = false) -> void:
	get_viewport().gui_release_focus()
	var ray := gizmo.ray_at(at)
	var handle := gizmo.handle_at(at) if model.brush.is_empty() else ""
	if not model.brush.is_empty():
		_place_brush(ray)
		return
	_press = at
	_pressed_id = model.pick(ray[0], ray[1])
	_was_primary = not _pressed_id.is_empty() and _pressed_id == model.primary()
	# The handles lie over the selected object, so a press on one is a drag only once the mouse moves: until then it is a click.
	if not handle.is_empty() and drag.begin(handle, ray[0], ray[1]):
		return
	# A click on the selected object may mean the one behind it, so a selected one under the ray wins the press.
	if not adding and not _pressed_id.is_empty() and not model.selection.has(_pressed_id):
		model.select(PackedStringArray([_pressed_id]))


func _hit(ray: Array[Vector3]) -> Dictionary:
	return ray_fn.call(ray[0], ray[1]) if ray_fn.is_valid() else {}


## The way the camera looks, level.
func _facing() -> Vector3:
	var way := -camera.global_transform.basis.z
	way.y = 0.0
	return way.normalized() if way.length() > 0.01 else Vector3.FORWARD


func drag_to(at: Vector2) -> void:
	var ray := gizmo.ray_at(at)
	if drag.active():
		if _press != Vector2.INF and at.distance_to(_press) <= DRAG_START * look.unit:
			return
		_press = Vector2.INF
		say(drag.update(ray[0], ray[1]))
	elif _boxing:
		gizmo.marquee = Rect2(_press, at - _press).abs()
		gizmo.queue_redraw()
	elif _press == Vector2.INF:
		_hover(at, ray)
	elif at.distance_to(_press) > DRAG_START * look.unit:
		if _pressed_id.is_empty() or not model.selection.has(_pressed_id):
			_boxing = true
		elif drag.begin("body", ray[0], ray[1]):
			_press = Vector2.INF


func release(at: Vector2, adding: bool = false) -> void:
	if drag.active() and _press == Vector2.INF:
		drag.finish()
	elif _boxing:
		_select_box(Rect2(_press, at - _press).abs(), adding)
	elif _press != Vector2.INF:
		if adding:
			if not _pressed_id.is_empty():
				model.toggle(_pressed_id)
		elif _was_primary:
			var ray := gizmo.ray_at(at)
			model.select(PackedStringArray([model.pick(ray[0], ray[1], _pressed_id)]))
		else:
			model.select(PackedStringArray() if _pressed_id.is_empty() else PackedStringArray([_pressed_id]))
	_let_go()


func _select_box(area: Rect2, adding: bool) -> void:
	var ids := model.selection.duplicate() if adding else PackedStringArray()
	for row in model.rows():
		var object_id := str(row["id"])
		var spot := model.active.placement(object_id)
		if not spot.is_empty() and gizmo.inside(spot["pos"], area):
			ids.append(object_id)
	model.select(ids)


func _hover(at: Vector2, ray: Array[Vector3]) -> void:
	if Time.get_ticks_msec() - _hovered_at < HOVER_MS:
		return
	_hovered_at = Time.get_ticks_msec()
	gizmo.hot = gizmo.handle_at(at) if model.brush.is_empty() else ""
	gizmo.hover_shape = {}
	gizmo.hover_text = ""
	if _corner != null:
		var far := _hit(ray)
		if not far.is_empty():
			var box := model.area_box(_corner, far["position"])
			gizmo.hover_shape = {"pos": box.position, "yaw": 0.0, "box": AABB(Vector3(-box.size.x * 0.5, 0.0, -box.size.z * 0.5), box.size), "size": Vector3.ZERO}
			gizmo.hover_text = model.box_label(box)
	elif not model.brush.is_empty():
		var hit := _hit(ray)
		if not hit.is_empty():
			gizmo.hover_shape = {"pos": model.snapped_on_ground(hit["position"]), "yaw": 0.0, "box": AABB(Vector3(-0.4, 0.0, -0.4), Vector3(0.8, 1.8, 0.8)), "size": Vector3.ZERO}
			gizmo.hover_text = model.brush
	elif gizmo.hot.is_empty():
		var under := model.pick(ray[0], ray[1])
		if not under.is_empty():
			gizmo.hover_shape = _shape_of(under)
			gizmo.hover_text = model.label_of(under)
	gizmo.queue_redraw()


# --- keys and buttons ---

func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and not looking and take_key(key):
		get_viewport().set_input_as_handled()


## Runs the key; false leaves it to the game.
func take_key(key: InputEventKey) -> bool:
	if key.is_command_or_control_pressed():
		return _take_ctrl(key)
	if key.alt_pressed or model.active == null:
		return false
	if ARROWS.has(key.keycode):
		return _nudge(key)
	match key.keycode:
		KEY_ESCAPE:
			# Back one step at a time, then out: walking -> cursor -> closed. It never reaches the game's menu.
			if not _step_back():
				if looking:
					set_looking(false)
				else:
					close_wanted.emit()
			return true
		KEY_DELETE, KEY_BACKSPACE:
			return model.remove_selected() or true
		KEY_Q:
			return model.turn_by(model.angle) or true
		KEY_E:
			return model.turn_by(-model.angle) or true
		KEY_G:
			return run_action(&"snap")
		KEY_H:
			return run_action(&"keys")
		KEY_M:
			var hit := _hit(gizmo.ray_at(size * 0.5 if looking else _cursor)) if gizmo.ready_camera() else {}
			return not hit.is_empty() and (model.move_to(model.snapped_on_ground(hit["position"])) or true)
	return _forward(key)


func _forward(key: InputEventKey) -> bool:
	var holder: Array[bool] = [false]
	model.run(func() -> bool:
		holder[0] = model.active.handle_key(key)
		return holder[0])
	return holder[0]


func _take_ctrl(key: InputEventKey) -> bool:
	match key.keycode:
		KEY_Z:
			return run_action(&"redo" if key.shift_pressed else &"undo")
		KEY_Y:
			return run_action(&"redo")
		KEY_D:
			return model.duplicate_selected() or true
		KEY_A:
			model.select_all()
			return true
		KEY_F:
			list_dock.search_box.grab_focus()
			return true
		KEY_S:
			return (key.shift_pressed and model.active != null and _forward(key)) or run_action(&"save")
	return false


## Escape: ends the drag, then puts the brush away, then clears the selection; after that the game's menu gets it.
func _step_back() -> bool:
	if _corner != null:
		_drop_corner()
	elif drag.active() or _boxing:
		_let_go()
	elif not model.brush.is_empty():
		model.set_brush(model.brush)
	elif not model.selection.is_empty():
		model.select(PackedStringArray())
	else:
		return false
	return true


## The arrows move along the world axis nearest to where they point on screen.
func _nudge(key: InputEventKey) -> bool:
	if model.selection.is_empty():
		return false
	var way := ARROWS[key.keycode]
	if model.flat:
		way = Vector3(way.x, way.y - way.z, 0.0)
	elif way.y == 0.0 and gizmo.ready_camera():
		way = (Basis(Vector3.UP, snappedf(camera.global_rotation.y, PI * 0.5)) * way).round()
	var step := model.grid if model.grid > 0.0 else 0.1
	model.move_by(way * step * (4.0 if key.shift_pressed else 1.0))
	return true


func run_action(what: StringName) -> bool:
	match what:
		&"undo":
			model.undo()
		&"redo":
			model.redo()
		&"save":
			model.save()
		&"revert":
			model.revert()
		&"export":
			export_active()
		&"snap":
			model.set_snap(not model.snap_on)
		&"keys":
			_keys_shown = not _keys_shown
			bars.hints.visible = _keys_shown
		&"details":
			details_wanted.emit((bars.buttons[&"details"] as Button).button_pressed)
		&"close":
			close_wanted.emit()
	bars.refresh()
	return true


## Writes the open tab's objects to a file and the clipboard; the path, or "".
func export_active() -> String:
	if model.active == null:
		return ""
	var text := model.active.export_text()
	if text.is_empty():
		say("nothing to export")
		return ""
	var path := Files.path_for(map_id, model.active.id())
	var why := Files.write(path, text)
	DisplayServer.clipboard_set(text)
	say("exported to %s and the clipboard" % ProjectSettings.globalize_path(path) if why.is_empty() else why)
	return path if why.is_empty() else ""


## Loads an exported file, or the clipboard when [param path] is empty.
func import_from(path: String) -> bool:
	var text := DisplayServer.clipboard_get() if path.is_empty() else Files.read(path)
	if text.strip_edges().is_empty():
		say("the clipboard is empty" if path.is_empty() else "cannot read %s" % path)
		return false
	return model.import_text(text)

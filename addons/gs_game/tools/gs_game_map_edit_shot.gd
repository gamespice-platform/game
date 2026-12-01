extends SceneTree

## Frames of a game's in-game map editor (GSGameMapEditMode), written as PNGs. Run through gs_game_map_edit_shot.sh on a GPU box.
## The game's real client (offline) is loaded, F9 is pressed as a key event, and the editor is driven with real input events: a left click at the crosshair places a point, W and Z switch to weapon and zone points, mouse motion turns the view. Nothing is called on the editor that a player's hands do not reach, except the team pick (the number keys are sent as key events too).
## Options after `--`: `--scene=res://x.tscn` (default: the main scene), `--size=1280x720`, `--out=res://screenshots/map_edit` (a folder), `--frames=N` (settle frames before each shot, default 40), `--ready=property` (default `player`), `--set=key=value` (a property of the scene root, repeatable), `--timeout=SEC` (default 120), `--wait=SEC` (real seconds to let a loading gate or spawn cover finish before the first shot, default 0), `--turn=PX` (relative mouse motion between placements in 3D, default 160), `--no-weapons`, `--no-zones`, `--no-spawns` (a game whose workbench has no spawn profile, such as Airdrift).
## 2D games (the mode has a camera2d_fn and no camera_fn) get the same sequence on the plane: clicks beside the screen centre (the player sits there), no turning.
## Files: 1_play (before F9), 2_edit_on, 3_spawn, 4_weapon, 5_zone, 6_final; the missing tools are skipped and say so. Exit 0 with every shot written, 2 without a scene, 3 when the client never became ready, 4 for a flat frame (a null renderer), 5 when F9 did not start the editor.

const DEFAULT_SIZE := Vector2i(1280, 720)

var _scene_path := ""
var _out := "res://screenshots/map_edit"
var _frames := 40
var _ready_property := "player"
var _timeout := 120.0
var _turn := 160.0
var _wait := 0.0
var _weapons := true
var _zones := true
var _spawns := true
var _size := DEFAULT_SIZE
var _props := {}
var _node: Node = null
var _mode: GSGameMapEditMode = null
var _log := PackedStringArray()
var _started := false
var _elapsed := 0.0


func _initialize() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	_scene_path = str(ProjectSettings.get_setting("application/run/main_scene", ""))
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--scene="):
			_scene_path = argument.trim_prefix("--scene=")
		elif argument.begins_with("--size="):
			var parts := argument.trim_prefix("--size=").split("x")
			if parts.size() == 2:
				_size = Vector2i(int(parts[0]), int(parts[1]))
		elif argument.begins_with("--out="):
			_out = argument.trim_prefix("--out=")
		elif argument.begins_with("--frames="):
			_frames = int(argument.trim_prefix("--frames="))
		elif argument.begins_with("--ready="):
			_ready_property = argument.trim_prefix("--ready=")
		elif argument.begins_with("--timeout="):
			_timeout = float(argument.trim_prefix("--timeout="))
		elif argument.begins_with("--wait="):
			_wait = float(argument.trim_prefix("--wait="))
		elif argument.begins_with("--turn="):
			_turn = float(argument.trim_prefix("--turn="))
		elif argument == "--no-weapons":
			_weapons = false
		elif argument == "--no-zones":
			_zones = false
		elif argument == "--no-spawns":
			_spawns = false
		elif argument.begins_with("--set="):
			var pair := argument.trim_prefix("--set=").split("=", true, 1)
			if pair.size() == 2:
				_props[pair[0]] = str_to_var(pair[1])
	root.size = _size
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	var packed := load(_scene_path) as PackedScene
	if packed == null:
		printerr("map_edit_shot: scene %s did not load" % _scene_path)
		quit(2)
		return
	_node = packed.instantiate()
	_props["force_offline"] = _props.get("force_offline", true)
	for key: String in _props:
		if key in _node:
			_node.set(key, _props[key])
	root.add_child(_node)


func _process(delta: float) -> bool:
	if _node == null or _started:
		return false
	_elapsed += delta
	if _elapsed > _timeout:
		_give_up()
		return true
	if _ready_property != "" and _ready_property in _node and not is_instance_valid(_node.get(_ready_property)):
		return false
	_mode = _find_mode(_node)
	if _mode == null or _mode.workbench == null or _mode.workbench.api == null:
		return false
	_started = true
	_run.call_deferred()
	return false


func _give_up() -> void:
	printerr("map_edit_shot: no GSGameMapEditMode with a workbench after ", _timeout, " s; ready property: ", _ready_property)
	quit(3)


func _run() -> void:
	# Edits go to a scratch folder, never the player's own config.
	var rt: Object = _mode.workbench.api.get("runtime")
	if rt != null:
		rt.set("save_root", "user://map_edit_shot")
	await _settle(_frames)
	if _wait > 0.0:
		await create_timer(_wait).timeout
	if not await _shot("1_play"):
		return
	_press(KEY_F9)
	await _settle(8)
	if not _mode.is_active():
		printerr("map_edit_shot: F9 did not start the editor (action %s, events %s)" % [GSGameMapEditMode.TOGGLE_ACTION, InputMap.action_get_events(GSGameMapEditMode.TOGGLE_ACTION)])
		quit(5)
		return
	if not await _shot("2_edit_on"):
		return
	var flat := not _mode.camera_fn.is_valid()
	await _tool_sequence(flat)
	if not await _shot("6_final"):
		return
	print("map_edit_shot: ", ", ".join(_log))
	quit(0)


func _tool_sequence(flat: bool) -> void:
	var ed := _mode.editor
	var before := (ed.get("points") as Dictionary).size()
	if not flat:
		# A player has clicked to play, so the pointer is the view's; a first click that only captures it would place nothing.
		_capture_pointer()
		await _look_down(flat)
	if _spawns:
		_press(KEY_1)
		await _settle(2)
		await _click(flat, Vector2(-220, -120))
		await _settle(6)
		# A click on an existing point selects it instead of adding one (the crosshair can sit on a spawn): remove that one and click again, so the frame shows a point placed at the crosshair.
		if not flat and (ed.get("points") as Dictionary).size() <= before:
			_press(KEY_DELETE)
			await _settle(6)
			await _click(flat)
			await _settle(6)
		var after := (ed.get("points") as Dictionary).size()
		_log.append("spawn %d -> %d (selected %s)" % [before, after, str(ed.get("selected"))])
		await _shot("3_spawn")
	await _turn_view(flat)
	if _weapons and _mode.weapon_shown_fn.is_valid() and not _mode.weapon_ids.is_empty():
		_press(KEY_W)
		await _settle(6)
		var w0 := (ed.get("points") as Dictionary).size()
		await _click(flat, Vector2(240, -100))
		await _settle(6)
		_log.append("weapon %d -> %d (%s)" % [w0, (ed.get("points") as Dictionary).size(), str(ed.get("place_weapon"))])
		await _shot("4_weapon")
		_press(KEY_W)
		await _settle(6)
	else:
		_log.append("weapon tool skipped")
	await _turn_view(flat)
	await _look_down(flat)
	if _zones and _mode.zone_shown_fn.is_valid() and not _mode.zone_ids.is_empty():
		_press(KEY_Z)
		await _settle(6)
		await _aim_at_ground(flat)
		var z0 := (ed.get("points") as Dictionary).size()
		await _click(flat, Vector2(-200, 160))
		await _settle(6)
		_log.append("zone %d -> %d (%s)" % [z0, (ed.get("points") as Dictionary).size(), str(ed.get("place_zone"))])
		await _shot("5_zone")
		_press(KEY_Z)
		await _settle(6)
	else:
		_log.append("zone tool skipped")


## Tilts a 3D view toward the floor, where a placed point can stand; the crosshair of a level view often meets a far wall.
func _look_down(flat: bool) -> void:
	await _aim(flat, Vector2(0.0, _turn * 0.6))


## Feeds mouse motion the way a player's hand does and logs when the view did not turn (a game that ignores synthetic motion shows no change, and its clicks then land on the same far wall).
func _aim(flat: bool, relative: Vector2) -> void:
	if flat:
		return
	var camera := root.get_viewport().get_camera_3d() if root != null else null
	var before := camera.global_transform.basis.z if camera != null else Vector3.ZERO
	var motion := InputEventMouseMotion.new()
	motion.relative = relative
	motion.position = Vector2(_size) / 2.0
	Input.parse_input_event(motion)
	await _settle(6)
	if camera != null and camera.global_transform.basis.z.is_equal_approx(before):
		_log.append("aim: the view ignored the motion %s" % relative)


## Turns the view back toward the floor when the crosshair meets nothing (a narrow course: the yaw between placements can leave it over the void), and logs when no turn finds ground.
func _aim_at_ground(flat: bool) -> void:
	if flat or not _mode.ray_fn.is_valid():
		return
	var steps: Array[Vector2] = [Vector2.ZERO, Vector2(-_turn, 0.0), Vector2(-_turn * 0.5, 0.0), Vector2(_turn * 0.25, _turn * 0.3), Vector2(0.0, _turn * 0.3)]
	for step in steps:
		if step != Vector2.ZERO:
			await _aim(flat, step)
		var camera := _mode.camera_fn.call() as Camera3D
		if camera != null and not (_mode.ray_fn.call(camera.global_position, -camera.global_transform.basis.z) as Dictionary).is_empty():
			return
	_log.append("aim: no ground at the crosshair")


## Captures the pointer. A game that reads the capture from a flag of its own (`mouse_capture_override`, as FC does) gets it set, since a windowless or remote display may not report the captured mode back.
func _capture_pointer() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if _node != null and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED and "mouse_capture_override" in _node:
		_node.set("mouse_capture_override", true)


func _turn_view(flat: bool) -> void:
	if flat:
		return
	await _aim(flat, Vector2(_turn, 0.0))


func _click(flat: bool, offset := Vector2.ZERO) -> void:
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = Vector2(_size) / 2.0 + (offset if flat else Vector2.ZERO)
	click.global_position = click.position
	Input.parse_input_event(click)
	await process_frame
	click = click.duplicate()
	click.pressed = false
	Input.parse_input_event(click)


func _press(code: Key) -> void:
	var down := InputEventKey.new()
	down.physical_keycode = code
	down.keycode = code
	down.pressed = true
	Input.parse_input_event(down)
	var up := down.duplicate() as InputEventKey
	up.pressed = false
	Input.parse_input_event(up)


func _settle(frames: int) -> void:
	for _i in frames:
		await process_frame


func _shot(name: String) -> bool:
	await _settle(_frames if name != "1_play" else 2)
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	if _is_flat(image):
		printerr("map_edit_shot: the frame is one flat colour (", image.get_pixel(0, 0), "); not a render")
		quit(4)
		return false
	var path := ProjectSettings.globalize_path("%s/%s.png" % [_out, name])
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	image.save_png(path)
	print("wrote ", path, " (", image.get_width(), " x ", image.get_height(), ")")
	return true


func _find_mode(node: Node) -> GSGameMapEditMode:
	if node is GSGameMapEditMode:
		return node
	for child in node.get_children():
		var found := _find_mode(child)
		if found != null:
			return found
	return null


func _is_flat(image: Image) -> bool:
	var first := image.get_pixel(0, 0)
	for y in range(0, image.get_height(), 7):
		for x in range(0, image.get_width(), 7):
			if image.get_pixel(x, y) != first:
				return false
	return true

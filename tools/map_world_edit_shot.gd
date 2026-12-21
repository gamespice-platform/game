extends SceneTree

## Frames of GSGameMapEditMode's world-doc editor (Shift+F9) on the suite's fixture world, for the visual judge: a floor, a sun and a camera, the mode driven by real input events. `tools/map_world_edit_shot.sh` (1920x1080 into screenshots/map_world_edit/; `heavy -- timeout 600` routes it to a GPU box).
## Files: 1_open, 2_select, 3_place_tags, 4_check, 5_details, 6_all. Exit 0 with every shot written, 2 without GameSpice Spawn, 4 for a flat frame (a null renderer), 5 when Shift+F9 did not start the editor.

const Suite := preload("res://examples/headless_map_world_edit.gd")

const ROOT := "user://map_world_edit_shot"
const OUT := "res://screenshots/map_world_edit"
## The overview camera: from here no two gizmos of the fixture line up on screen.
const OVERVIEW := Vector3(-4.0, 13.0, 26.0)

var _camera: Camera3D = null
var _mode: GSGameMapEditMode = null


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not GSGameMapEditMode.world_available():
		printerr("map_world_edit_shot: GameSpice Spawn is not linked")
		quit(2)
		return
	DirAccess.make_dir_recursive_absolute(ROOT + "/worlds/t1")
	var path := ROOT + "/worlds/t1/t1.json"
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(Suite.fixture(), "\t"))
	f.close()
	DirAccess.remove_absolute(ROOT + "/worlds/t1/t1.edits.json")
	var world := _stage()
	_mode = GSGameMapEditMode.new()
	_mode.world = world
	_mode.camera_fn = func() -> Camera3D: return _camera
	_mode.ray_fn = _floor_ray
	_mode.map_id_fn = func() -> String: return "t1"
	_mode.world_doc_fn = func() -> String: return path
	_mode.world_permit_fn = func() -> bool: return true
	root.add_child(_mode)
	await _settle(10)
	_look(OVERVIEW, Vector3(-1.0, 0.0, 0.0))
	_press(KEY_F9, true)
	await _settle(20)
	if not _mode.is_world_active():
		printerr("map_world_edit_shot: Shift+F9 did not start the world editor")
		quit(5)
		return
	var bad := not await _shot("1_open")
	# aim at the blue spawn's post from the side away from the control point, and click
	_look(Vector3(2.0, 9.0, -14.0), Vector3(10.0, 0.9, 0.0))
	await _click_centre()
	bad = not await _shot("2_select") or bad
	# place a spawn on the floor ahead, tag it ffa and gungame
	_look(OVERVIEW, Vector3(-8.0, 0.0, 12.0))
	_point_at_centre()
	await _settle(2)
	_press(KEY_P)
	# a quarter turn, so its facing arrow lies across the view rather than along its post
	for i in 6:
		_press(KEY_Q)
	_press(KEY_1)
	_press(KEY_3)
	await _settle(10)
	bad = not await _shot("3_place_tags") or bad
	_look(OVERVIEW, Vector3(-1.0, 0.0, 0.0))
	_press(KEY_V)
	await _settle(10)
	bad = not await _shot("4_check") or bad
	_press(KEY_V)
	var details := _mode.shell.bars.buttons[&"details"] as Button
	details.button_pressed = true
	_mode.shell.run_action(&"details")
	await _settle(10)
	bad = not await _shot("5_details") or bad
	details.button_pressed = false
	_mode.shell.run_action(&"details")
	_mode.shell.model.select_all()
	await _settle(10)
	bad = not await _shot("6_all") or bad
	quit(4 if bad else 0)


## A floor with a sharp checker and a collision plane (for the check overlay's floor rays), a sun and an environment, so the gizmos sit on something.
func _stage() -> Node3D:
	var world := Node3D.new()
	world.name = "World"
	root.add_child(world)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.32, 0.38, 0.46)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.55, 0.57, 0.6)
	world.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55.0, 35.0, 0.0)
	sun.shadow_enabled = true
	world.add_child(sun)
	var floor_mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(80.0, 80.0)
	floor_mesh.mesh = plane
	var mat := StandardMaterial3D.new()
	# 2 m squares, sharp edges, darker than the gizmos so thin lines stand out
	mat.uv1_scale = Vector3(20.0, 20.0, 1.0)
	mat.albedo_texture = _checker()
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS_ANISOTROPIC
	mat.roughness = 1.0
	floor_mesh.material_override = mat
	world.add_child(floor_mesh)
	# the check overlay rays the physics space for floors; give it one
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.shape = WorldBoundaryShape3D.new()
	body.add_child(shape)
	world.add_child(body)
	_camera = Camera3D.new()
	_camera.fov = 70.0
	world.add_child(_camera)
	_camera.make_current()
	var cross := Label.new()
	cross.text = "+"
	cross.add_theme_font_size_override(&"font_size", 28)
	cross.add_theme_color_override(&"font_outline_color", Color.BLACK)
	cross.add_theme_constant_override(&"outline_size", 4)
	cross.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	var layer := CanvasLayer.new()
	layer.add_child(cross)
	world.add_child(layer)
	return world


func _checker() -> ImageTexture:
	var img := Image.create(2, 2, false, Image.FORMAT_RGB8)
	img.set_pixel(0, 0, Color(0.36, 0.37, 0.39))
	img.set_pixel(1, 1, Color(0.36, 0.37, 0.39))
	img.set_pixel(1, 0, Color(0.24, 0.25, 0.27))
	img.set_pixel(0, 1, Color(0.24, 0.25, 0.27))
	var tex := ImageTexture.create_from_image(img)
	return tex


## The floor (y = 0) as the editor's world ray.
func _floor_ray(from: Vector3, dir: Vector3) -> Dictionary:
	if absf(dir.y) < 0.0001:
		return {}
	var t := -from.y / dir.y
	if t <= 0.0:
		return {}
	return {"position": from + dir * t, "normal": Vector3.UP}


func _look(at: Vector3, target: Vector3) -> void:
	_camera.global_position = at
	_camera.look_at(target, Vector3.UP)


func _press(code: Key, shift := false) -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.shift_pressed = shift
	e.pressed = true
	root.push_input(e)
	var up := e.duplicate() as InputEventKey
	up.pressed = false
	root.push_input(up)


func _point_at_centre() -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = Vector2(root.size) / 2.0
	motion.global_position = motion.position
	root.push_input(motion)


func _click_centre() -> void:
	_point_at_centre()
	for down: bool in [true, false]:
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = down
		click.position = Vector2(root.size) / 2.0
		click.global_position = click.position
		root.push_input(click)
		await _settle(2)
	await _settle(8)


func _settle(frames: int) -> void:
	for i in frames:
		await process_frame


## Saves the frame; false when it is flat (one colour: a null renderer).
func _shot(file: String) -> bool:
	await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	var out := "%s/%s.png" % [OUT, file]
	img.save_png(out)
	var flat := img.get_pixel(0, 0) == img.get_pixel(img.get_width() / 2, img.get_height() / 2) and img.get_pixel(0, 0) == img.get_pixel(img.get_width() - 1, img.get_height() - 1)
	print("map_world_edit_shot: %s %s" % [out, "FLAT" if flat else "ok"])
	return not flat

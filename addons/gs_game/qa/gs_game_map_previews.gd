extends Node
## Candidate stills for a map's start-menu picture. Starts the game on one map through the start menu's own options, waits
## until it has a camera, then photographs the spot from around and above it, without the HUD.
##   <scene> -- [--map ID] [--mode ID] [--out DIR] [--settle SECONDS] [--ahead METRES,METRES]
## --ahead: the same ring again that far along the way the player faces, for maps that all start on the same spot.
## Without --map: every map in game/start.json, each in a process of its own. On a GPU box, from gs-bootstrap:
##   gpu.sh shot <game> xvfb-run -a -s "-screen 0 960x540x24" godot --path . --resolution 960x540 <scene>
## A person picks one per map; it becomes `game/map_previews/<id>.webp` (480x270). Tool only: no game loads it.

const OPTIONS := preload("../runtime/gs_game_start_options.gd")
const PROBE := preload("gs_game_start_probe.gd")
const SIZE := Vector2i(960, 540)
const HEIGHTS: Array[float] = [2.5, 8.0, 20.0, 45.0]
const TURNS := 4
## Seconds a game gets to put a camera up.
const LIMIT := 100.0


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	if not args.has("--map"):
		_every_map(args)
		return
	get_tree().current_scene = null
	_run.call_deferred()


func _every_map(args: PackedStringArray) -> void:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://game/start.json"))
	var failed := 0
	for map: Dictionary in ((data as Dictionary).get("maps", []) if data is Dictionary else []):
		var line := PackedStringArray(["--path", ProjectSettings.globalize_path("res://"), "--resolution", "960x540", scene_file_path, "--"])
		line.append_array(args)
		line.append_array(["--map", str(map["id"])])
		var said := []
		if OS.execute(OS.get_executable_path(), line, said, true) != 0:
			failed += 1
		print("".join(said))
	get_tree().quit(1 if failed > 0 else 0)


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var map := _argument(args, "--map", "")
	var out := _argument(args, "--out", "screenshots/map_previews").path_join(map)
	if not out.is_absolute_path():
		out = ProjectSettings.globalize_path("res://" + out)
	var _made := DirAccess.make_dir_recursive_absolute(out)
	OPTIONS.publish(map, _argument(args, "--mode", ""), {}, [])
	var _hooked := get_tree().node_added.connect(_no_bots)
	var _changed := get_tree().change_scene_to_file(str(ProjectSettings.get_setting("application/run/main_scene")))
	var until := Time.get_ticks_msec() + int(LIMIT * 1000.0)
	var settle := float(_argument(args, "--settle", "12"))
	while get_viewport().get_camera_3d() == null and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	await get_tree().create_timer(settle, true, false, true).timeout
	var main := get_viewport().get_camera_3d()
	if main == null:
		print("not ok %s: no camera in %d s" % [map, int(LIMIT)])
		get_tree().quit(1)
		return
	if not _on_map(map):
		print("not ok %s: the game is on another map, nothing saved" % map)
		get_tree().quit(1)
		return
	print("ok %s: %d stills in %s" % [map, await _shoot(main, out), out])
	get_tree().quit(0)


## A picture of another map under this one's name is worse than none.
func _on_map(map: String) -> bool:
	for node: Node in get_tree().root.find_children("*", "", true, false):
		if node != self and not PROBE.places(node, map).is_empty():
			return true
	return false


func _no_bots(node: Node) -> void:
	if &"offline_bots" in node:
		node.set(&"offline_bots", 0)


func _shoot(main: Camera3D, out: String) -> int:
	var view := SubViewport.new()
	view.size = SIZE
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	view.world_3d = main.get_world_3d()
	view.msaa_3d = Viewport.MSAA_4X
	var camera := Camera3D.new()
	camera.environment = main.environment
	camera.attributes = main.attributes
	camera.cull_mask = main.cull_mask
	camera.far = 4000.0
	camera.fov = 70.0
	view.add_child(camera)
	add_child(view)
	camera.make_current()
	camera.global_transform = main.global_transform
	var saved := await _save(view, out.path_join("0_view.png"))
	var facing := main.global_rotation.y
	saved += await _ring(view, camera, main.global_position, facing, out, "")
	var forward := Vector3.FORWARD.rotated(Vector3.UP, facing)
	for metres: String in _argument(OS.get_cmdline_user_args(), "--ahead", "").split(",", false):
		var spot := main.global_position + forward * float(metres)
		var down := PhysicsRayQueryParameters3D.create(spot + Vector3.UP * 1000.0, spot + Vector3.DOWN * 1000.0)
		var ground := view.world_3d.direct_space_state.intersect_ray(down)
		if not ground.is_empty():
			spot = (ground["position"] as Vector3) + Vector3.UP * 2.0
		saved += await _ring(view, camera, spot, facing, out, metres + "m_")
	return saved


func _ring(view: SubViewport, camera: Camera3D, at: Vector3, facing: float, out: String, prefix: String) -> int:
	var saved := 0
	var space := view.world_3d.direct_space_state
	for height: float in HEIGHTS:
		for turn: int in TURNS:
			var way := Vector3(0.0, height, height * 1.4).rotated(Vector3.UP, facing + TAU * turn / TURNS)
			var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(at + way.normalized(), at + way))
			var spot: Vector3 = at + way if hit.is_empty() else (hit["position"] as Vector3) - way.normalized() * 0.5
			if spot.distance_to(at) < 1.5:
				continue
			# From high up the picture is of the map, so look past the spot rather than at it.
			camera.look_at_from_position(spot, at - Vector3(way.x, 0.0, way.z) * 0.5)
			saved += await _save(view, out.path_join("%s%d_%d.png" % [prefix, int(height), turn]))
	return saved


func _save(view: SubViewport, path: String) -> int:
	for i: int in 4:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return 1 if view.get_texture().get_image().save_png(path) == OK else 0


static func _argument(args: PackedStringArray, name_: String, fallback: String) -> String:
	var at := args.find(name_)
	return args[at + 1] if at >= 0 and at + 1 < args.size() else fallback

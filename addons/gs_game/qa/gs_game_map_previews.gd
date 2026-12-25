extends Node
## Candidate stills for a map's start-menu picture. Starts the game on one map through the start menu's own options, waits
## until it has a camera, then photographs the spot from around and above it, without the HUD.
##   <scene> -- [--map ID] [--mode ID] [--out DIR] [--settle SECONDS] [--ahead METRES,METRES]
## --ahead: the same ring again that far along the way the player faces, for maps that all start on the same spot.
## --along NODE: and the same ring along that node's `points` (a road, a course), for games that start away from the map.
## `*` matches anything and `{map}` is the map's id: `--along "Route_*{map}"`.
## --member NAME: the game is on the map when a node's NAME holds it, for a game that has the map before it draws it.
## Without --map: every map in game/start.json, each in a process of its own.
##   <scene> -- --packs [--maps ID,ID] [--jobs N] [--size 480x270]
## --packs: every published map the game has no picture of, downloaded and started the way the menu does. `--list` only names them.
## On a GPU box, from gs-bootstrap:
##   gpu.sh shot <game> xvfb-run -a -s "-screen 0 960x540x24" godot --path . --resolution 960x540 <scene>
## A person picks one per map; it becomes `game/map_previews/<id>.webp` (480x270), or for a pack map a 320x180 `<id>.jpg` with
## an import marker of type "keep". Tool only: no game loads it.

const OPTIONS := preload("../runtime/gs_game_start_options.gd")
const PROBE := preload("gs_game_start_probe.gd")
const CONTENT := preload("../runtime/gs_game_start_content.gd")
const HEIGHTS: Array[float] = [2.5, 8.0, 20.0, 45.0]
const TURNS := 4
const ALONG: Array[float] = [0.05, 0.3, 0.55, 0.8]
const SOURCE_FOLDERS: PackedStringArray = ["res://maps", "res://maps/imported", "res://maps/imported_dm", "res://maps/custom",
	"res://world", "res://worlds", "res://worlds_dm", "res://courses"]
## Seconds a game gets to be on the map, its download included.
const LIMIT := 240.0

var _size := Vector2i(960, 540)


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var size := _argument(args, "--size", "960x540").split("x")
	_size = Vector2i(int(size[0]), int(size[1]))
	if not args.has("--map"):
		if args.has("--packs"):
			_every_pack_map.call_deferred(args)
		else:
			_every_map(args)
		return
	get_tree().current_scene = null
	_run.call_deferred()


func _every_map(args: PackedStringArray) -> void:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://game/start.json"))
	var failed := 0
	for map: Dictionary in ((data as Dictionary).get("maps", []) if data is Dictionary else []):
		var line := _renderer()
		line.append_array(["--path", ProjectSettings.globalize_path("res://"), "--resolution", "960x540", scene_file_path, "--"])
		line.append_array(args)
		line.append_array(["--map", str(map["id"])])
		var said := []
		if OS.execute(OS.get_executable_path(), line, said, true) != 0:
			failed += 1
		print("".join(said))
	get_tree().quit(1 if failed > 0 else 0)


## The renderer this process runs on, for a child: a child starts the engine itself, past any wrapper that
## picked the card, and would draw in the project's compatibility renderer (Mesa software under Xvfb).
func _renderer() -> PackedStringArray:
	return PackedStringArray([
		"--rendering-method", RenderingServer.get_current_rendering_method(),
		"--rendering-driver", RenderingServer.get_current_rendering_driver_name(),
	])


## The published maps, as the start menu lists them.
func _pack_rows() -> Array:
	var content := CONTENT.install(get_tree())
	if content == null:
		print("not ok this build has no content client")
		return []
	await content.call(&"wait_listed")
	var rows: Array = content.call(&"rows")
	# A game that lists its own published maps (`maps_script`) names the pack and version it plays.
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://game/start.json"))
	var listing := str((data as Dictionary).get("maps_script", "")) if data is Dictionary else ""
	if listing != "":
		var script := load(listing) as GDScript
		for row: Dictionary in (Array(script.call(&"start_menu_maps")) if script != null else []):
			if row.get("delivery") == "game" and str(row.get("pack", "")) != "":
				rows.append(row)
	return rows


func _every_pack_map(args: PackedStringArray) -> void:
	var wanted := _argument(args, "--maps", "").split(",", false)
	var ids := PackedStringArray()
	for row: Dictionary in await _pack_rows():
		var id := str(row["id"])
		if not ids.has(id) and (wanted.has(id) if not wanted.is_empty() else CONTENT.held_picture(CONTENT.OWN_PREVIEWS, id) == null):
			var _added := ids.append(id)
	print("PACK MAPS %d without a picture: %s" % [ids.size(), ",".join(ids)])
	if args.has("--list"):
		get_tree().quit(0)
		return
	var running := {}
	var failed := 0
	var at := 0
	while at < ids.size() or not running.is_empty():
		while at < ids.size() and running.size() < maxi(1, int(_argument(args, "--jobs", "1"))):
			var line := _renderer()
			line.append_array(["--path", ProjectSettings.globalize_path("res://"), "--resolution", "960x540", scene_file_path, "--"])
			line.append_array(args)
			line.append_array(["--map", ids[at]])
			running[OS.create_process(OS.get_executable_path(), line)] = ids[at]
			at += 1
		await get_tree().create_timer(0.5, true, false, true).timeout
		for pid: int in running.keys():
			if OS.is_process_running(pid):
				continue
			if OS.get_process_exit_code(pid) != 0:
				failed += 1
				print("not ok %s: exit %d" % [running[pid], OS.get_process_exit_code(pid)])
			var _was := running.erase(pid)
	print("PACK MAPS done, %d failed" % failed)
	get_tree().quit(1 if failed > 0 else 0)


## Downloads the published map [param id]. The mode to start it in, or null when it could not be had.
func _fetch(id: String) -> Variant:
	for row: Dictionary in await _pack_rows():
		if str(row["id"]) != id:
			continue
		var content := get_tree().root.get_node(NodePath(CONTENT.NODE_NAME))
		# Only what was published may be photographed, never map files linked into a checkout.
		for folder: String in SOURCE_FOLDERS:
			if _holds_map(folder, id):
				print("not ok %s: this checkout holds the map itself, in %s" % [id, folder])
				return null
		var pack := str(row.get("key", ""))
		var version := str(await content.call(&"_latest", pack)) if pack != "" else str(row.get("version", ""))
		if pack == "":
			pack = str(row.get("pack", ""))
		if version == "":
			pack = str(row.get("pack", ""))
			version = str(await content.call(&"_latest", pack))
		print("from %s: pack %s version %s" % [id, pack, version])
		if version == "":
			print("not ok %s: no published version" % id)
			return null
		var got: GSResult = await content.call(&"prepare", id)
		if not got.ok:
			print("not ok %s: %s" % [id, got.error])
			return null
		var modes: Array = row.get("modes", [])
		if not modes.is_empty():
			return str(modes[0])
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://game/start.json"))
		for mode: Dictionary in ((data as Dictionary).get("modes", []) if data is Dictionary else []):
			if str(mode["id"]) == str(row.get("map_kind", "")):
				return str(mode["id"])
		return ""
	print("not ok %s: not a published map" % id)
	return null


static func _holds_map(folder: String, id: String) -> bool:
	if DirAccess.dir_exists_absolute(folder.path_join(id)):
		return true
	return Array(ResourceLoader.list_directory(folder)).any(func(file: String) -> bool: return file.get_file().get_basename() == id)


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var map := _argument(args, "--map", "")
	var mode := _argument(args, "--mode", "")
	if args.has("--packs"):
		var found: Variant = await _fetch(map)
		if found == null:
			get_tree().quit(1)
			return
		if mode == "":
			mode = found
	var out := _argument(args, "--out", "screenshots/map_previews").path_join(map)
	if not out.is_absolute_path():
		out = ProjectSettings.globalize_path("res://" + out)
	var _made := DirAccess.make_dir_recursive_absolute(out)
	OPTIONS.publish(map, mode, {}, [])
	var _hooked := get_tree().node_added.connect(_no_bots)
	var _changed := get_tree().change_scene_to_file(str(ProjectSettings.get_setting("application/run/main_scene")))
	var until := Time.get_ticks_msec() + int(LIMIT * 1000.0)
	var settle := float(_argument(args, "--settle", "12"))
	var member := _argument(args, "--member", "")
	# A game may open on its default map and change to this one once it has it, so the camera alone says nothing.
	while (get_viewport().get_camera_3d() == null or not _on_map(map, member)) and Time.get_ticks_msec() < until:
		await get_tree().create_timer(0.25, true, false, true).timeout
	await get_tree().create_timer(settle, true, false, true).timeout
	var main := get_viewport().get_camera_3d()
	if main == null:
		print("not ok %s: no camera in %d s" % [map, int(LIMIT)])
		get_tree().quit(1)
		return
	if not _on_map(map, member):
		print("not ok %s: the game is on another map, nothing saved" % map)
		get_tree().quit(1)
		return
	print("ok %s: %d stills in %s" % [map, await _shoot(main, out), out])
	get_tree().quit(0)


## A picture of another map under this one's name is worse than none. With [param member], only that member of a node counts.
func _on_map(map: String, member: String) -> bool:
	for node: Node in get_tree().root.find_children("*", "", true, false):
		var held := PROBE.places(node, map) if node != self else PackedStringArray()
		if held.has(member) if member != "" else not held.is_empty():
			return true
	return false


func _no_bots(node: Node) -> void:
	if &"offline_bots" in node:
		node.set(&"offline_bots", 0)


func _shoot(main: Camera3D, out: String) -> int:
	var view := SubViewport.new()
	view.size = _size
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
	# What a player sees on turning around: the only good views where a ceiling is close.
	for turn: int in range(1, TURNS):
		camera.global_rotation = Vector3(0.0, facing + TAU * turn / TURNS, 0.0)
		saved += await _save(view, out.path_join("0_%d.png" % turn))
	saved += await _ring(view, camera, main.global_position, facing, out, "")
	var forward := Vector3.FORWARD.rotated(Vector3.UP, facing)
	for metres: String in _argument(OS.get_cmdline_user_args(), "--ahead", "").split(",", false):
		var spot := main.global_position + forward * float(metres)
		var down := PhysicsRayQueryParameters3D.create(spot + Vector3.UP * 1000.0, spot + Vector3.DOWN * 1000.0)
		var ground := view.world_3d.direct_space_state.intersect_ray(down)
		if not ground.is_empty():
			spot = (ground["position"] as Vector3) + Vector3.UP * 2.0
		saved += await _ring(view, camera, spot, facing, out, metres + "m_")
	return saved + await _along(view, camera, out)


func _along(view: SubViewport, camera: Camera3D, out: String) -> int:
	var args := OS.get_cmdline_user_args()
	var wanted := _argument(args, "--along", "").replace("{map}", _argument(args, "--map", ""))
	if wanted == "":
		return 0
	var road := get_tree().root.find_child(wanted, true, false) as Node3D
	if road == null or not &"points" in road or (road.get(&"points") as PackedVector3Array).size() < 2:
		print("not ok no node %s with points to follow" % wanted)
		return 0
	var points: PackedVector3Array = road.get(&"points")
	var saved := 0
	for part: float in ALONG:
		var index := mini(int(part * points.size()), points.size() - 2)
		var way := road.global_basis * (points[index + 1] - points[index])
		var at := road.global_transform * points[index] + Vector3.UP * 2.0
		saved += await _ring(view, camera, at, atan2(-way.x, -way.z), out, "along%d_" % int(part * 100.0))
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
	var still := view.get_texture().get_image()
	# A camera inside a wall sees one colour. That is no candidate, and a GPU box takes it for a render that failed.
	var small := still.duplicate() as Image
	small.resize(16, 9, Image.INTERPOLATE_BILINEAR)
	var darkest := 1.0
	var brightest := 0.0
	for at in 144:
		var light := small.get_pixel(at % 16, floori(at / 16.0)).get_luminance()
		darkest = minf(darkest, light)
		brightest = maxf(brightest, light)
	if brightest - darkest < 0.02:
		return 0
	return 1 if still.save_png(path) == OK else 0


static func _argument(args: PackedStringArray, name_: String, fallback: String) -> String:
	var at := args.find(name_)
	return args[at + 1] if at >= 0 and at + 1 < args.size() else fallback

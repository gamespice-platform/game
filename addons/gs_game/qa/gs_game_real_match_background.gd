extends RefCounted

## Start-menu background stills (--background N): a spectator camera in the live match of [code]gs_game_real_match.gd[/code], no HUD.
## Every [member interval] seconds it looks for a framing with players in view (behind one of them, or facing him), renders it at
## [member size] and saves <out>/<item>/bg_<score>_<n>.png; a person picks the best. Tool-only.
## A game whose players are not plain physics bodies defines `_background_actors()` in its real_match.gd; one with more to
## hide defines `_background_hide()` (nodes).

## How far (metres, times the body scale) behind the subject the camera tries, with the side step and height of each.
const SPOTS: Array[Vector3] = [
	Vector3(1.0, 1.7, 2.6), Vector3(-1.0, 1.7, 2.6), Vector3(1.8, 1.3, 3.6), Vector3(-1.8, 1.3, 3.6),
	Vector3(0.8, 2.8, 4.5), Vector3(-2.5, 2.2, 5.5), Vector3(1.6, 0.9, -3.2), Vector3(-1.6, 1.2, -4.0),
	Vector3(3.5, 1.5, 1.0), Vector3(-3.5, 1.5, 1.0), Vector3(3.0, 4.0, 6.0),
]
## Actors further than this (metres, times the body scale) from the camera do not count toward a frame's score.
const SEEN := 30.0

var shots := 40
## Seconds of play between tries, and the most seconds spent per item (0 = unlimited).
var interval := 1.5
var limit := 180.0
## Seconds of driven play before the first try, so the match has started to happen.
var warmup := 15.0
var size := Vector2i(1920, 1080)
var fov := 68.0
## Stretches every camera spot: for subjects far bigger than a player (vehicles).
var distance := 1.0

var _host: SceneTree = null
var _view: SubViewport = null
var _camera: Camera3D = null


func _init(host: SceneTree, options: Dictionary) -> void:
	_host = host
	shots = int(options.get("--background", shots))
	interval = float(options.get("--background-interval", interval))
	limit = float(options.get("--background-limit", limit))
	warmup = float(options.get("--background-warmup", warmup))
	distance = float(options.get("--background-distance", distance))


## Films [param item]; returns how many stills were saved.
func shoot(item: String) -> int:
	var dir := ProjectSettings.globalize_path("res://%s/%s" % [_host.out_dir, item]) if not String(_host.out_dir).is_absolute_path() \
		else "%s/%s" % [_host.out_dir, item]
	DirAccess.make_dir_recursive_absolute(dir)
	_open()
	# A game's set-up lives in its _arm (the weapon in hand, the bots it adds itself), as for a clip.
	if not _host.clips.is_empty():
		_host._asked = _host.clips[0]
		await _host._arm(_host.clips[0])
	# A countdown or an unarmed grace stands everyone still: the game's own ready check waits it out (bounded).
	await _host._until_ready(60.0)
	var saved := 0
	var frame := 0
	var waited := 0.0
	var warm := 0.0
	# Why tries gave no still, for the log.
	var unframed := 0
	var dim := 0
	while warm < warmup:
		_act(frame)
		frame += 1
		await _host._seconds(interval)
		warm += interval
	while saved < shots and (limit <= 0.0 or waited < limit):
		_act(frame)
		frame += 1
		await _host._seconds(interval)
		waited += interval
		var pick := _frame()
		if pick.is_empty():
			unframed += 1
			continue
		_place(pick)
		_hide()
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var img: Image = _view.get_texture().get_image()
		if img == null:
			continue
		var lum := _luminance(img)
		if lum < 0.07 or lum > 0.85:
			dim += 1
			continue
		var path := "%s/bg_%03d_%03d.png" % [dir, clampi(int(float(pick.score) * 100.0), 0, 999), saved]
		if img.save_png(path) != OK:
			_host.errors += 1
			printerr("REALMATCH_BG cannot save %s" % path)
			break
		saved += 1
	_host._release_inputs()
	print("REALMATCH_BG %s: %d stills in %.0f s (%d players at the end, %d tries with no framing, %d too dark or bright)" % [
		item, saved, waited, _actors().size(), unframed, dim])
	_view.queue_free()
	if saved == 0:
		_host.errors += 1
	return saved


## Keeps the local player playing for frame [param i].
func _act(i: int) -> void:
	var me: Node = _host.client.get("player") as Node
	if me != null and is_instance_valid(me):
		_host._third_person(true)
		_host._drive(me, i)


func _open() -> void:
	_view = SubViewport.new()
	_view.size = size
	_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_view.world_3d = _host.root.world_3d
	_view.msaa_3d = Viewport.MSAA_4X
	_view.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
	_host.root.add_child(_view)
	_camera = Camera3D.new()
	_camera.fov = fov
	_camera.far = 2000.0
	_view.add_child(_camera)
	var main: Camera3D = _host.root.get_camera_3d()
	if main != null:
		_camera.environment = main.environment
		_camera.attributes = main.attributes
		_camera.cull_mask = main.cull_mask


## The best framing right now as {at, look, score}, or empty when no actor can be seen well.
func _frame() -> Dictionary:
	var actors: Array = _actors()
	if actors.is_empty():
		return {}
	var sc: float = _host._body_scale()
	var space: PhysicsDirectSpaceState3D = (actors[0] as Node3D).get_world_3d().direct_space_state
	var skip: Array[RID] = []
	# A player's own bodies (a hull on a plain Node3D, hitboxes) never block the view of it.
	for a: Node in actors:
		var bodies: Array = a.find_children("*", "CollisionObject3D", true, false)
		bodies.append(a)
		for b: Node in bodies:
			if b is CollisionObject3D:
				skip.append((b as CollisionObject3D).get_rid())
	var best := {}
	for subject: Node3D in actors:
		var chest := subject.global_position + Vector3(0.0, 1.1 * sc, 0.0)
		var other: Node3D = null
		for o: Node3D in actors:
			if o != subject and (other == null or o.global_position.distance_to(subject.global_position) < other.global_position.distance_to(subject.global_position)):
				other = o
		var ahead := -subject.global_basis.z
		if other != null and other.global_position.distance_to(subject.global_position) < SEEN * sc:
			ahead = other.global_position - subject.global_position
		ahead = Vector3(ahead.x, 0.0, ahead.z).normalized()
		if ahead.length() < 0.5:
			ahead = Vector3.FORWARD
		var turn := Basis(Vector3.UP, atan2(-ahead.x, -ahead.z))
		for spot in SPOTS:
			var at := subject.global_position + turn * (spot * sc * distance)
			if not _clear(space, chest, at, skip) or not _roomy(space, at, skip, 0.35 * sc):
				continue
			# A front spot looks back at the subject; a behind one past him toward the other.
			var look := chest + ahead * (3.0 * sc if spot.z > 0.0 else 0.0)
			var score := _score(space, at, look, chest, actors, skip, sc)
			if score > float(best.get("score", 0.6)):
				best = {"at": at, "look": look, "score": score}
	return best


## Players in view (bigger is better, the subject most) plus how much open room the frame has; 0 when the subject is hidden.
func _score(space: PhysicsDirectSpaceState3D, at: Vector3, look: Vector3, chest: Vector3, actors: Array, skip: Array[RID], sc: float) -> float:
	var forward := (look - at).normalized()
	if absf(forward.y) > 0.9 or not _clear(space, at, chest, skip):
		return 0.0
	var basis := Basis.looking_at(forward)
	var half_v := tan(deg_to_rad(fov) * 0.5)
	var half_h := half_v * float(size.x) / float(size.y)
	var score := 0.0
	for a: Node3D in actors:
		var p := a.global_position + Vector3(0.0, 1.1 * sc, 0.0)
		var local := basis.inverse() * (p - at)
		var depth := -local.z
		if depth < 1.2 * sc or depth > SEEN * sc:
			continue
		if absf(local.x) > depth * half_h * 0.9 or absf(local.y) > depth * half_v * 0.85:
			continue
		if _clear(space, at, p, skip):
			score += clampf(5.0 * sc / depth, 0.15, 1.2)
	# Open view: a wall across the frame makes a flat picture.
	var open := 0.0
	for x: float in [-0.7, -0.35, 0.0, 0.35, 0.7]:
		for y: float in [-0.3, 0.3]:
			var ray := basis * Vector3(x * half_h, y * half_v, -1.0).normalized()
			var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(at, at + ray * 60.0 * sc, 0xFFFFFFFF, skip))
			open += 1.0 if hit.is_empty() else clampf(at.distance_to(hit.position) / (14.0 * sc), 0.0, 1.0)
	return score + open * 0.12


func _clear(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, skip: Array[RID]) -> bool:
	return space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to, 0xFFFFFFFF, skip)).is_empty()


## No surface within [param room] of [param at]: the camera never sits against or inside a wall.
func _roomy(space: PhysicsDirectSpaceState3D, at: Vector3, skip: Array[RID], room: float) -> bool:
	for dir: Vector3 in [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.FORWARD, Vector3.BACK]:
		if not _clear(space, at, at + dir * room, skip):
			return false
	return true


func _place(pick: Dictionary) -> void:
	_camera.global_position = pick.at
	_camera.look_at(pick.look)


## The players a still may frame: the host's `_background_actors()`, else every visible, living physics character or vehicle.
func _actors() -> Array:
	if _host.has_method(&"_background_actors"):
		return _host.call(&"_background_actors")
	var out: Array = []
	for type: String in ["CharacterBody3D", "VehicleBody3D"]:
		for node: Node in _host.root.find_children("*", type, true, false):
			if (node as Node3D).is_visible_in_tree() and _host._alive(node):
				out.append(node)
	return out


## What a still leaves out: world-space labels, gs-ui's health tags, the first-person view model, and the host's `_background_hide()`.
func _hidden() -> Array:
	var out: Array = _host.root.find_children("*", "Label3D", true, false)
	out.append_array(_host.root.find_children("HealthTag*", "Node3D", true, false))
	out.append_array(_host._view_model_nodes())
	if _host.has_method(&"_background_hide"):
		out.append_array(_host.call(&"_background_hide"))
	return out


## World-space text (name tags, health bars, prompts) and the first-person view model do not belong in the picture. Layers, not
## `visible`: the game shows its tags again every frame. The HUD is on the window, not in this view.
func _hide() -> void:
	for node: Node in _hidden():
		var drawn: Array = node.find_children("*", "VisualInstance3D", true, false)
		drawn.append(node)
		for v: Node in drawn:
			if v is VisualInstance3D:
				(v as VisualInstance3D).layers = 0


static func _luminance(img: Image) -> float:
	var sum := 0.0
	for x in 32:
		for y in 18:
			sum += img.get_pixel(x * img.get_width() / 32, y * img.get_height() / 18).get_luminance()
	return sum / 576.0

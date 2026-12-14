class_name GSGameMapRoam
extends SceneTree

## The map roam every game shares (docs/map-roam.md): walks a map as a player could and captures what the judge needs. Follows a nav mesh baked from the map's brushes (a raycast grid when none bakes) through every spawn, room and open area: a frame every --step metres at eye height, a spin at each spawn and chokepoint.
## At each stop it flags, with no judge, missing-texture fallbacks, untextured flat-colour props (blue ones as "blue-flat-prop"), navy-patch and known-bad wall textures and stretched UVs. Coverage is the share of walkable sample points seen from some stop. Tool-only: no API level.
## A game extends this in tools/map_roam.gd and overrides `_load_map` (and the other hooks); tools/map_roam.sh drives it: `godot --path . --script tools/map_roam.gd -- [--maps a,b] [--out DIR] [--step 4] [--spin 8] [--max-frames 150] [--eye 1.7] [--local-packs DIR]` -> <out>/<map>/_frames/roam/f_NNN.jpg and report.json

const BOT_NAV := "res://addons/gs_bot/runtime/gs_bot_nav.gd"
const AGENT := {"radius": 0.4, "height": 1.8, "climb": 0.5}
const VIEW_RANGE := 40.0
const OPEN_VIEW := 3.0
const VOID_SHARE := 0.34
const LEDGE_REACH := 2.0
const LEDGE_DROP := 3.0
const NAVY_SHARE := 0.08
const STRETCH_RATIO := 4.0
const STRETCH_AREA := 0.25
const BAD_PICK := "(?i)(facade\\d+|coral_fort_wall)"
const VEHICLE := "(?i)(car|truck|van|vehicle|bus|jeep|taxi|sedan)"

const ORIG_SUFFIX := "_orig"

var _out := "screenshots/map_roam"
var _maps: PackedStringArray = []
var _local_packs := ""
## Where the unconverted `<id>_orig` packs are staged (`--orig-packs DIR`, each `<id>_orig/` a folder); a game's [method _load_original] reads from it.
var _orig_packs := ""
var _map_count := 2
var _step := 4.0
var _spin := 8
var _max_frames := 150
var _eye := 1.7
var _cam: Camera3D
var _space: PhysicsDirectSpaceState3D
var _seen_pts := {}
## Views [method _stop_shots] dropped as rim or sky, for the report (a GPU box copies back files, not the log).
var _dropped := 0
var _tex_cache := {}
var _surf_cache := {}
var _flags := {}
var _meshes: Array[MeshInstance3D] = []
var _swept := {}


# Hooks a game overrides

## Scratch settings so the run leaves the player's saved ones alone; keep the result alive.
func _scratch() -> Variant:
	return null


## Whether [param tex] is the game's generated stand-in rather than a texture read from a file. Default: no resource path. A game that mounts
## packs at run time (textures then have no path either) overrides this with a pixel comparison.
func _is_stand_in(tex: Texture2D) -> bool:
	return tex.resource_path == ""


## Mounts one staged pack the way a fetched one is (--local-packs DIR holds <id>/ folders). Return an ok result.
func _mount_pack(_id: String, _dir: String) -> GSResult:
	return GSResult.fail("no_mount_pack", "this game's map_roam.gd does not override _mount_pack")


## Builds the ORIGINAL (unconverted, its own textures and models) of map [param _id] under holder, same return as [method _load_map], at the
## same world coordinates as the converted map. An empty dictionary: this game has no original of it (the roam of `<id>_orig` is then skipped).
func _load_original(_id: String, _holder: Node3D) -> Dictionary:
	return {}


## The maps to roam when --maps is absent.
func _default_maps() -> PackedStringArray:
	return PackedStringArray()


## Builds the map under holder (scene, lighting, collision) and returns {"scene": Node (the visible meshes to sweep), "body": Node3D (collision, for the raycast grid), "spawns": Array[Vector3],
## "nav_source": Node3D or null (what GSBotNav bakes; the body when null; freed after the bake)}. An empty dictionary: no such map. May be a coroutine; the roam awaits it.
func _load_map(_id: String, _holder: Node3D) -> Dictionary:
	return {}



func _initialize() -> void:
	_parse_args()
	_run.call_deferred()


func _user_args() -> PackedStringArray:
	# `--flag=value` (the shot tool passes --out and --fps so): a bare folder after `--out` would be taken by a game's drop intake for a map.
	var args: PackedStringArray = []
	for a in OS.get_cmdline_user_args():
		args.append_array(a.split("=", true, 1) if a.begins_with("--") else PackedStringArray([a]))
	return args


func _parse_args() -> void:
	var a := _user_args()
	var i := 0
	while i < a.size():
		var v: String = a[i + 1] if i + 1 < a.size() else ""
		match a[i]:
			"--maps", "--map":
				_maps = v.split(",", false)
			"--out":
				_out = v
			"--step":
				_step = maxf(1.0, float(v))
			"--spin":
				_spin = maxi(0, int(v))
			"--max-frames":
				_max_frames = maxi(10, int(v))
			"--eye":
				_eye = float(v)
			"--local-packs":
				_local_packs = v
			"--orig-packs":
				_orig_packs = v
			"--map-count":
				_map_count = maxi(1, int(v))
		i += 2


func _run() -> void:
	var _keep: Variant = _scratch()
	if _local_packs != "":
		for id in DirAccess.get_directories_at(_local_packs):
			if id.ends_with(ORIG_SUFFIX):
				continue
			var res: GSResult = _mount_pack(id, _local_packs.path_join(id))
			if not res.ok:
				printerr("map_roam: mounting %s failed: %s" % [id, str(res.error)])
				quit(1)
				return
	if _maps.is_empty():
		if _local_packs != "":
			for id in DirAccess.get_directories_at(_local_packs):
				if not id.ends_with(ORIG_SUFFIX):
					_maps.append(id)
		else:
			_maps = _default_maps()
			if _maps.size() > _map_count:
				_maps = _maps.slice(0, _map_count)
	# The shipped client runs 16x anisotropic (GSFxRenderQuality); the engine default of 2x smears and bands a floor seen at a grazing angle, which the judge then reads as a map defect.
	root.anisotropic_filtering_level = Viewport.ANISOTROPY_16X
	var failed := 0
	for id in _maps:
		var ok: bool = await _roam(id)
		failed += int(not ok)
		if ok and not id.ends_with(ORIG_SUFFIX):
			# The original beside the converted one, from the same camera coordinates; a game with no original pack of it skips this.
			var orig_ok: bool = await _roam(id + ORIG_SUFFIX, id)
			if not orig_ok:
				print("map_roam: no original of %s, only the converted roam is written" % id)
	quit(1 if failed > 0 else 0)


## [param plan_of]: the converted map this one (`<id>_orig`, loaded by [method _load_original]) replays; its recorded
## camera positions and yaws are used as they are, so both roams look from the same coordinates.
func _roam(id: String, plan_of: String = "") -> bool:
	_seen_pts.clear()
	_flags.clear()
	_swept.clear()
	_meshes.clear()
	var holder := Node3D.new()
	root.add_child(holder)
	var replay: Dictionary = _read_plan(plan_of) if plan_of != "" else {}
	var loaded: Dictionary = await (_load_original(plan_of, holder) if plan_of != "" else _load_map(id, holder))
	if loaded.is_empty():
		if plan_of == "":
			push_error("map_roam: no map %s" % id)
		holder.queue_free()
		return false
	var scene: Node = loaded.scene
	var body: Node3D = loaded.body
	var spawns: Array[Vector3] = []
	spawns.assign(loaded.spawns)
	_cam = Camera3D.new()
	_cam.fov = 75.0
	_cam.far = 400.0
	holder.add_child(_cam)
	_cam.make_current()
	for _i in 6:
		await physics_frame
	_space = root.world_3d.direct_space_state
	_collect_meshes(scene)

	var source := "replay"
	var samples := PackedVector3Array()
	var stops: Array[Dictionary] = []
	var shots: Array[Dictionary] = []
	if replay.is_empty():
		var pts := await _walkable(loaded.get("nav_source"), body, spawns)
		source = pts.source
		samples = pts.points
		stops = _plan(samples, spawns, pts.nav)
	else:
		samples = replay.samples
		shots.assign(replay.shots)
		var seen_stops := {}
		for sh: Dictionary in shots:
			seen_stops[sh.stop] = true
		stops.resize(seen_stops.size())
	print("ROAM %s: %d spawns, %d walkable samples (%s), %d stops" % [id, spawns.size(), samples.size(), source, stops.size()])

	var frames_dir := _fresh_frames_dir(id)
	if replay.is_empty():
		shots = _stop_shots(stops)
	var n := await _capture_shots(shots, samples, frames_dir)
	if replay.is_empty():
		_write_plan(id, samples, shots)
	_finish_report(id, plan_of, source, samples, stops.size(), n, spawns)
	holder.queue_free()
	await process_frame
	return true


func _fresh_frames_dir(id: String) -> String:
	var frames_dir := "%s/%s/_frames/roam" % [_out, id]
	DirAccess.make_dir_recursive_absolute(frames_dir)
	for old in DirAccess.get_files_at(frames_dir):
		DirAccess.remove_absolute(frames_dir.path_join(old))
	return frames_dir


## One shot per yaw of every stop; a spin stop gets `_spin` evenly spaced yaws. A view looking past the map's rim or from
## inside the sky ([method _void_view]) is dropped (a walk stop first turns to a yaw that is not); the plan written holds
## only what was kept, so `<id>_orig` replays the same coordinates. Every shot is kept when the filter would drop them all.
func _stop_shots(stops: Array[Dictionary]) -> Array[Dictionary]:
	var shots: Array[Dictionary] = []
	var all: Array[Dictionary] = []
	var si := 0
	for stop: Dictionary in stops:
		var yaws: Array[float] = [stop.yaw]
		if stop.spin:
			yaws = []
			for k in _spin:
				yaws.append(float(stop.yaw) + TAU * k / maxf(1.0, _spin))
		var eye := _eye_pos(stop.pos)
		for yaw in yaws:
			all.append({"pos": eye, "yaw": yaw, "kind": stop.kind, "stop": si})
			var use := yaw
			if _void_view(eye, yaw):
				use = NAN
				if not stop.spin:
					for off in [0.5, -0.5, 1.0, -1.0, 1.6, -1.6, PI]:
						if not _void_view(eye, yaw + off):
							use = yaw + off
							break
			if not is_nan(use):
				shots.append({"pos": eye, "yaw": use, "kind": stop.kind, "stop": si})
		si += 1
	_dropped = 0
	if shots.is_empty():
		return all
	_dropped = all.size() - shots.size()
	if shots.size() < all.size():
		print("ROAM: %d of %d views dropped as rim or sky" % [all.size() - shots.size(), all.size()])
	return shots


## Whether the camera at [param eye] facing [param yaw] sits inside a sky hull, or sees mostly void: of a fan of rays below
## the horizon across the frame, more than VOID_SHARE find nothing within the camera's far plane or end on a sky hull
## (gs-map's `hull_kind` meta). At and below the horizon only: an open map rightly shows sky above it, and at a rim the floor
## under the eye catches every ray pitched down, so the horizon row is what finds the void beyond.
func _void_view(eye: Vector3, yaw: float) -> bool:
	var inside := PhysicsPointQueryParameters3D.new()
	inside.position = eye
	for hit: Dictionary in _space.intersect_point(inside, 4):
		if _is_sky(hit.get("collider")):
			return true
	var lost := 0
	var total := 0
	for dy in [-0.6, -0.3, 0.0, 0.3, 0.6]:
		for pitch in [0.0, -0.12, -0.3]:
			var dir := Basis.from_euler(Vector3(pitch, yaw + dy, 0)) * Vector3.FORWARD
			var hit := _space.intersect_ray(PhysicsRayQueryParameters3D.create(eye, eye + dir * _cam.far))
			total += 1
			if hit.is_empty() or _is_sky(hit.get("collider")):
				lost += 1
	return float(lost) / total > VOID_SHARE


func _is_sky(collider: Variant) -> bool:
	return collider is Object and is_instance_valid(collider) and str((collider as Object).get_meta(&"hull_kind", "")) == "sky"


## Renders every shot to a jpg, marks what it saw and sweeps for flags; returns the frame count.
func _capture_shots(shots: Array[Dictionary], samples: PackedVector3Array, frames_dir: String) -> int:
	var n := 0
	for sh: Dictionary in shots:
		var pos: Vector3 = sh.pos
		_cam.global_transform = Transform3D(Basis.from_euler(Vector3(0, sh.yaw, 0)), pos)
		await process_frame
		await RenderingServer.frame_post_draw
		var img := root.get_viewport().get_texture().get_image()
		if img != null:
			img.save_jpg("%s/f_%03d.jpg" % [frames_dir, n], 0.9)
		n += 1
		_mark_seen(samples, pos)
		_sweep(pos, n - 1, sh.kind)
	return n


func _finish_report(id: String, plan_of: String, source: String, samples: PackedVector3Array, stop_count: int, n: int, spawns: Array[Vector3]) -> void:
	var cov := 100.0 * _seen_pts.size() / maxf(1.0, samples.size())
	var report := _report(id, source, samples.size(), cov, stop_count, n, spawns.size())
	report["views_dropped"] = _dropped
	if plan_of != "":
		report["replays"] = plan_of
	DirAccess.make_dir_recursive_absolute("%s/%s" % [_out, id])
	var f := FileAccess.open("%s/%s/report.json" % [_out, id], FileAccess.WRITE)
	f.store_string(JSON.stringify(report, "  "))
	f.close()
	_coverage_png(id, samples, spawns)
	print("ROAMREPORT %s" % JSON.stringify(report))
	print("ROAM %s" % JSON.stringify({"map": id, "coverage_pct": snappedf(cov, 0.1), "frames": n, "flags": report.flag_counts, "source": source}))


## Records the camera shots of the converted map's roam so `<id>_orig` replays them.
func _write_plan(id: String, samples: PackedVector3Array, shots: Array[Dictionary]) -> void:
	var rows: Array = []
	for sh in shots:
		var p: Vector3 = sh.pos
		rows.append({"pos": [p.x, p.y, p.z], "yaw": sh.yaw, "kind": sh.kind, "stop": sh.stop})
	var pts: Array = []
	for p in samples:
		pts.append([p.x, p.y, p.z])
	DirAccess.make_dir_recursive_absolute("%s/%s" % [_out, id])
	var f := FileAccess.open("%s/%s/plan.json" % [_out, id], FileAccess.WRITE)
	f.store_string(JSON.stringify({"shots": rows, "samples": pts}))
	f.close()


## The shots and samples [method _write_plan] recorded for [param id]; empty when none.
func _read_plan(id: String) -> Dictionary:
	var f := FileAccess.open("%s/%s/plan.json" % [_out, id], FileAccess.READ)
	if f == null:
		return {}
	var d: Variant = JSON.parse_string(f.get_as_text())
	if not d is Dictionary:
		return {}
	var shots: Array[Dictionary] = []
	for r: Dictionary in d.shots:
		var p: Array = r.pos
		shots.append({"pos": Vector3(p[0], p[1], p[2]), "yaw": float(r.yaw), "kind": str(r.kind), "stop": int(r.stop)})
	var samples := PackedVector3Array()
	for p: Array in d.samples:
		samples.append(Vector3(p[0], p[1], p[2]))
	return {"shots": shots, "samples": samples}


# walkable points

## The nav mesh's triangle centres thinned to one per metre-and-a-half cell, or a raycast grid when nothing bakes.
func _walkable(src: Node3D, body: Node3D, spawns: Array[Vector3]) -> Dictionary:
	var nav = load(BOT_NAV).new()  # by path: gs-bot is not part of this addon's own CI
	var res: GSResult = nav.bake(src if src != null else body, AGENT, 0, [])
	if src != null and src != body:
		src.queue_free()
	var cells := {}
	if res.ok and nav.mesh != null and nav.mesh.get_polygon_count() > 0:
		var verts: PackedVector3Array = nav.mesh.get_vertices()
		for p in nav.mesh.get_polygon_count():
			var poly: PackedInt32Array = nav.mesh.get_polygon(p)
			for t in range(1, poly.size() - 1):
				var c: Vector3 = (verts[poly[0]] + verts[poly[t]] + verts[poly[t + 1]]) / 3.0
				cells[Vector3i(floori(c.x / 1.5), floori(c.y / 1.5), floori(c.z / 1.5))] = c
		# Large triangles hold a lot of floor: their edge midpoints fill the gaps.
		for p in nav.mesh.get_polygon_count():
			var poly: PackedInt32Array = nav.mesh.get_polygon(p)
			for t in poly.size():
				var m: Vector3 = (verts[poly[t]] + verts[poly[(t + 1) % poly.size()]]) / 2.0
				var key := Vector3i(floori(m.x / 1.5), floori(m.y / 1.5), floori(m.z / 1.5))
				if not cells.has(key):
					cells[key] = m
		if cells.size() > 0:
			var kept := _connected(cells, spawns, nav)
			return {"source": "navmesh", "points": PackedVector3Array(kept), "nav": nav}
	return {"source": "raycast-grid", "points": _grid_points(body, spawns), "nav": null}


## Only the walkable cells joined to a spawn (or, with no spawn on the mesh, the largest island): a stray nav island far
## from the map sent the tour, and so the camera, out into the void past it.
func _connected(cells: Dictionary, spawns: Array[Vector3], nav: Variant) -> Array:
	var comp := {}
	var sizes: Array[int] = []
	for start: Vector3i in cells:
		if comp.has(start):
			continue
		var id := sizes.size()
		var count := 0
		var todo: Array[Vector3i] = [start]
		comp[start] = id
		while todo.size() > 0:
			var c: Vector3i = todo.pop_back()
			count += 1
			for dx in range(-1, 2):
				for dz in range(-1, 2):
					for dy in range(-2, 3):
						var n := c + Vector3i(dx, dy, dz)
						if cells.has(n) and not comp.has(n):
							comp[n] = id
							todo.append(n)
		sizes.append(count)
	var keep := {}
	for s in spawns:
		var q: Vector3 = nav.closest(s)
		var key := Vector3i(floori(q.x / 1.5), floori(q.y / 1.5), floori(q.z / 1.5))
		for dy in range(-2, 3):
			var k := key + Vector3i(0, dy, 0)
			if comp.has(k):
				keep[comp[k]] = true
	if keep.is_empty():
		keep[sizes.find(sizes.max())] = true
	var out := []
	for key: Vector3i in cells:
		if keep.has(comp[key]):
			out.append(cells[key])
	return out


func _grid_points(body: Node3D, spawns: Array[Vector3]) -> PackedVector3Array:
	var box := AABB()
	var first := true
	for c in body.get_children():
		var hull := (c as CollisionShape3D).shape as ConvexPolygonShape3D if c is CollisionShape3D else null
		if hull == null:
			continue
		for p in hull.points:
			var w := (c as Node3D).transform * p
			box = AABB(w, Vector3.ZERO) if first else box.expand(w)
			first = false
	var out := PackedVector3Array()
	var ext := Vector3(minf(box.size.x, 600.0), 0, minf(box.size.z, 600.0))
	var x := box.position.x
	while x < box.position.x + ext.x:
		var z := box.position.z
		while z < box.position.z + ext.z:
			var hit := _space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(x, box.end.y + 1.0, z), Vector3(x, box.position.y - 1.0, z)))
			if not hit.is_empty() and (hit.normal as Vector3).y > 0.7:
				var at: Vector3 = hit.position
				var head := _space.intersect_ray(PhysicsRayQueryParameters3D.create(at + Vector3(0, 0.1, 0), at + Vector3(0, 1.9, 0)))
				if head.is_empty():
					out.append(at)
			z += 2.0
		x += 2.0
	for s in spawns:
		out.append(s)
	return out


# route

## Stops: every spawn (spun), chokepoints (spun), then a greedy nearest-first tour of the samples every _step metres.
func _plan(samples: PackedVector3Array, spawns: Array[Vector3], nav: Variant) -> Array[Dictionary]:
	var stops: Array[Dictionary] = []
	for s in spawns:
		stops.append({"pos": _snap(s, nav), "yaw": 0.0, "spin": true, "kind": "spawn"})
	samples = _off_ledges(samples)
	var chokes := _chokepoints(samples)
	for c in chokes:
		stops.append({"pos": c, "yaw": 0.0, "spin": true, "kind": "choke"})
	var spun := stops.size() * maxi(1, _spin)
	var step := _step
	var tour: Array[Vector3] = []
	while true:
		tour = _tour(samples, spawns, step)
		if tour.size() + spun <= _max_frames or step > 60.0:
			break
		step *= 1.25
	var heading := Vector3.FORWARD
	for i in tour.size():
		# Face the next stop; the last keeps the heading it arrived on (a fixed -Z looked out of the map).
		if i + 1 < tour.size():
			var d := tour[i + 1] - tour[i]
			d.y = 0.0
			if d.length() > 0.1:
				heading = d.normalized()
		stops.append({"pos": tour[i], "yaw": _open_yaw(tour[i], atan2(-heading.x, -heading.z)), "spin": false, "kind": "walk"})
	return stops


## The samples with no open drop within LEDGE_REACH metres: a camera on a roof edge looks out over the map's rim at sky and
## void. A direction blocked by a wall at knee height is no drop; the set is kept whole when the filter would empty it.
func _off_ledges(samples: PackedVector3Array) -> PackedVector3Array:
	var kept := PackedVector3Array()
	for p in samples:
		var ledge := false
		for k in 8:
			var dir := Vector3(cos(k * PI / 4.0), 0, sin(k * PI / 4.0))
			var knee := p + Vector3(0, 0.4, 0)
			if not _space.intersect_ray(PhysicsRayQueryParameters3D.create(knee, knee + dir * LEDGE_REACH)).is_empty():
				continue
			var top := p + dir * LEDGE_REACH + Vector3(0, 0.5, 0)
			if _space.intersect_ray(PhysicsRayQueryParameters3D.create(top, top + Vector3(0, -LEDGE_DROP, 0))).is_empty():
				ledge = true
				break
		if not ledge:
			kept.append(p)
	return kept if kept.size() >= 10 else samples


## The yaw nearest the wanted one with at least OPEN_VIEW metres of clear air at eye height ahead: the next stop of a
## greedy tour can lie behind a wall, and a camera facing a wall (or the void past the map) shows the judge nothing.
## When no direction is open the wanted yaw is kept.
func _open_yaw(at: Vector3, want: float) -> float:
	var eye := at + Vector3(0, _eye, 0)
	for off in [0.0, 0.5, -0.5, 1.0, -1.0, 1.6, -1.6, PI]:
		var yaw: float = want + off
		var dir := Vector3(-sin(yaw), 0, -cos(yaw))
		var hit := _space.intersect_ray(PhysicsRayQueryParameters3D.create(eye, eye + dir * OPEN_VIEW))
		if hit.is_empty():
			return yaw
	return want


## Eye height above a floor point, lowered under a low ceiling so the camera never sits inside the brush above.
func _eye_pos(floor_at: Vector3) -> Vector3:
	var inside := PhysicsPointQueryParameters3D.new()
	inside.position = floor_at + Vector3(0, 0.6, 0)
	if not _space.intersect_point(inside, 1).is_empty():
		# A floor point whose chest is in a brush: the camera takes the clear height above it instead.
		for up in [1.0, 1.7, 2.4]:
			inside.position = floor_at + Vector3(0, up, 0)
			if _space.intersect_point(inside, 1).is_empty():
				return floor_at + Vector3(0, up, 0)
	var top := floor_at + Vector3(0, _eye + 0.3, 0)
	var hit := _space.intersect_ray(PhysicsRayQueryParameters3D.create(floor_at + Vector3(0, 0.2, 0), top))
	if hit.is_empty():
		return floor_at + Vector3(0, _eye, 0)
	return Vector3(floor_at.x, maxf(floor_at.y + 0.5, (hit.position as Vector3).y - 0.3), floor_at.z)


func _snap(p: Vector3, nav: Variant) -> Vector3:
	return nav.closest(p) if nav != null else p


func _tour(samples: PackedVector3Array, spawns: Array[Vector3], step: float) -> Array[Vector3]:
	var cells := {}
	for p in samples:
		cells[Vector3i(floori(p.x / step), floori(p.y / step), floori(p.z / step))] = p
	var left: Array = cells.values()
	var out: Array[Vector3] = []
	var at: Vector3 = spawns[0] if spawns.size() > 0 else (left[0] if left.size() > 0 else Vector3.ZERO)
	while left.size() > 0:
		var best := 0
		var bd := INF
		for i in left.size():
			var d := at.distance_squared_to(left[i])
			if d < bd:
				bd = d
				best = i
		at = left[best]
		out.append(at)
		left.remove_at(best)
	return out


## Doorways and corridors: narrow across, open along. Eight horizontal rays; the narrowest opposite pair under 2.4 m
## with the pair across it over 5 m. At most 12, none within 6 m of another.
func _chokepoints(samples: PackedVector3Array) -> Array[Vector3]:
	var out: Array[Vector3] = []
	var stride := maxi(1, samples.size() / 1500)
	for si in range(0, samples.size(), stride):
		if out.size() >= 12:
			break
		var p := samples[si] + Vector3(0, 1.0, 0)
		var d: Array[float] = []
		for k in 8:
			var dir := Vector3(cos(TAU * k / 8.0), 0, sin(TAU * k / 8.0))
			var hit := _space.intersect_ray(PhysicsRayQueryParameters3D.create(p, p + dir * 8.0))
			d.append(8.0 if hit.is_empty() else p.distance_to(hit.position))
		for k in 4:
			if d[k] + d[k + 4] < 2.4 and d[(k + 2) % 8] + d[(k + 6) % 8] > 5.0:
				var near := false
				for o in out:
					near = near or o.distance_to(samples[si]) < 6.0
				if not near:
					out.append(samples[si])
				break
	return out


# coverage

func _mark_seen(samples: PackedVector3Array, pos: Vector3) -> void:
	for i in samples.size():
		if _seen_pts.has(i):
			continue
		var p := samples[i] + Vector3(0, 1.0, 0)
		if pos.distance_squared_to(p) > VIEW_RANGE * VIEW_RANGE or not _cam.is_position_in_frustum(p):
			continue
		if _clear(pos, p):
			_seen_pts[i] = true


func _clear(from: Vector3, to: Vector3) -> bool:
	var hit := _space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to))
	return hit.is_empty() or from.distance_to(hit.position) > from.distance_to(to) - 0.6


func _coverage_png(id: String, samples: PackedVector3Array, spawns: Array[Vector3]) -> void:
	if samples.is_empty():
		return
	var box := AABB(samples[0], Vector3.ZERO)
	for p in samples:
		box = box.expand(p)
	var px := 640.0 / maxf(1.0, maxf(box.size.x, box.size.z))
	var img := Image.create(int(box.size.x * px) + 8, int(box.size.z * px) + 8, false, Image.FORMAT_RGB8)
	img.fill(Color(0.08, 0.08, 0.1))
	for i in samples.size():
		var x := int((samples[i].x - box.position.x) * px) + 4
		var y := int((samples[i].z - box.position.z) * px) + 4
		img.set_pixel(x, y, Color(0.2, 0.9, 0.3) if _seen_pts.has(i) else Color(0.95, 0.2, 0.2))
	for s in spawns:
		var x := int((s.x - box.position.x) * px) + 4
		var y := int((s.z - box.position.z) * px) + 4
		img.fill_rect(Rect2i(x - 2, y - 2, 5, 5), Color(1, 1, 0))
	img.save_png("%s/%s/coverage.png" % [_out, id])


# material and prop sweep

func _collect_meshes(node: Node) -> void:
	# Shadow proxies (shadow_*) exist only to cast shadows: their flat white no-material surfaces are not content.
	if str(node.name).begins_with("shadow_"):
		return
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		_meshes.append(node)
	for c in node.get_children():
		_collect_meshes(c)


func _sweep(pos: Vector3, frame: int, kind: String) -> void:
	for mi in _meshes:
		if not is_instance_valid(mi) or not mi.is_visible_in_tree():
			continue
		var box := mi.global_transform * mi.get_aabb()
		var near := Vector3(clampf(pos.x, box.position.x, box.end.x), clampf(pos.y, box.position.y, box.end.y), clampf(pos.z, box.position.z, box.end.z))
		if pos.distance_squared_to(near) > VIEW_RANGE * VIEW_RANGE:
			continue
		var c := box.get_center()
		if not (_cam.is_position_in_frustum(c) or _cam.is_position_in_frustum(near)):
			continue
		if not (_clear(pos, near) or _clear(pos, c)) and pos.distance_to(near) > 0.5:
			continue
		var uid := mi.get_instance_id()
		if _swept.has(uid):
			continue
		_swept[uid] = true
		for s in mi.mesh.get_surface_count():
			_check_surface(mi, s, box, pos, frame, kind)


func _check_surface(mi: MeshInstance3D, s: int, box: AABB, pos: Vector3, frame: int, _kind: String) -> void:
	var mat := mi.get_active_material(s)
	var path := str(mi.get_path())
	var is_prop := maxf(box.size.x, maxf(box.size.y, box.size.z)) < 12.0
	var is_vehicle := _matches(VEHICLE, path) or _matches(VEHICLE, mi.mesh.resource_path)
	var info := {"node": path, "surface": s, "frame": frame, "at": [snappedf(pos.x, 0.1), snappedf(pos.y, 0.1), snappedf(pos.z, 0.1)], "prop": is_prop, "vehicle": is_vehicle}
	if mat == null:
		_flag("no-material", "surface has no material", info)
		return
	var tex: Texture2D = null
	var tint := Color.WHITE
	var triplanar := false
	# Shared liquid shaders and alpha glass are intentionally textureless (procedural water/lava, tinted see-through glass), not flat-colour defects.
	var procedural := false
	if mat is StandardMaterial3D:
		procedural = (mat as StandardMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
		tex = (mat as StandardMaterial3D).albedo_texture
		tint = (mat as StandardMaterial3D).albedo_color
		triplanar = (mat as StandardMaterial3D).uv1_triplanar
	elif mat is ShaderMaterial:
		var sm := mat as ShaderMaterial
		var uniforms: Array[Dictionary] = []
		if sm.shader != null:
			uniforms.assign(sm.shader.get_shader_uniform_list())
		procedural = sm.shader != null and not uniforms.any(func(u: Dictionary) -> bool: return u.name == "albedo_tex")
		# gs-map's lightmapped shader samples its textures in world space (`metres`), so the mesh UVs are not what a player sees.
		triplanar = uniforms.any(func(u: Dictionary) -> bool: return u.name == "metres")
		tex = sm.get_shader_parameter("albedo_tex") as Texture2D
		var t: Variant = sm.get_shader_parameter("tint")
		if t is Color:
			tint = t
		elif t is Vector3:
			tint = Color(t.x, t.y, t.z)
	elif mat is BaseMaterial3D:
		tex = (mat as BaseMaterial3D).albedo_texture
	info["material"] = mat.resource_path if mat.resource_path != "" else mat.resource_name
	# The sky dome is a flat-gradient sphere by design.
	if tex == null and (procedural or path.ends_with("/Sky")):
		info["procedural_kind"] = true
	elif tex == null:
		var kind := "flat-colour"
		var is_blue := tint.s > 0.3 and tint.h * 360.0 >= 185.0 and tint.h * 360.0 <= 265.0
		info["colour"] = tint.to_html(false)
		if is_blue and (is_prop or is_vehicle):
			kind = "blue-flat-prop"
		elif not (is_prop or is_vehicle):
			kind = "flat-colour-surface"
		else:
			kind = "flat-colour-prop"
		_flag(kind, "no albedo texture, flat colour #%s" % tint.to_html(false), info)
	else:
		info["texture"] = tex.resource_path
		if _is_stand_in(tex):
			_flag("missing-texture-fallback", "generated stand-in texture (no file behind it)", info)
		else:
			var ti := _texture_info(tex)
			if ti.size() > 0:
				info["navy_share"] = ti.navy
				# The map layer's own "stand_in" material is the intentional dark-neutral prototype grid for a missing PBR set; its slate reads as
				# navy to the hue test but is not a bad pick (the missing set is reported elsewhere), so it is not a navy wall.
				var intentional: bool = info["material"] == "stand_in"
				if intentional:
					info["stand_in_kind"] = true
				elif ti.navy >= NAVY_SHARE and not is_prop:
					_flag("navy-wall", "navy patches cover %d%% of the texture" % roundi(100.0 * float(ti.navy)), info)
				elif ti.navy >= NAVY_SHARE and is_vehicle:
					_flag("navy-wall", "navy cast on a vehicle texture", info)
			if _matches(BAD_PICK, tex.resource_path) and not is_prop:
				_flag("bad-pick-texture", "known-bad wall pick %s" % tex.resource_path.get_file(), info)
	if not triplanar:
		var st := _stretch(mi.mesh, s, mi.global_transform)
		if st.ratio > STRETCH_RATIO and st.share > STRETCH_AREA:
			info["stretch_ratio"] = snappedf(st.ratio, 0.1)
			_flag("stretched-uv", "UV anisotropy %.1f over %d%% of the surface" % [st.ratio, roundi(st.share * 100.0)], info)


func _matches(pattern: String, text: String) -> bool:
	var re := RegEx.create_from_string(pattern)
	return text != "" and re.search(text) != null


## Share of 64x64-downscaled pixels that are dark navy or slate (hue 190-265, saturation >= 0.12, value < 0.45).
func _texture_info(tex: Texture2D) -> Dictionary:
	var key := tex.resource_path
	if _tex_cache.has(key):
		return _tex_cache[key]
	var out := {}
	var img := tex.get_image()
	if img != null and not img.is_empty():
		if img.is_compressed():
			img.decompress()
		img.resize(64, 64, Image.INTERPOLATE_BILINEAR)
		var navy := 0
		for y in 64:
			for x in 64:
				var c := img.get_pixel(x, y)
				var h := c.h * 360.0
				if h >= 190.0 and h <= 265.0 and c.s >= 0.12 and c.v < 0.45:
					navy += 1
		out = {"navy": snappedf(navy / 4096.0, 0.01)}
	_tex_cache[key] = out
	return out


## Per triangle, the singular values of the UV-to-world Jacobian: how much one axis of the texture is pulled over the other.
## Returns the area-weighted mean ratio over the stretched triangles and the share of area that is stretched.
func _stretch(mesh: Mesh, s: int, xf: Transform3D) -> Dictionary:
	var ckey := "%d:%d:%s" % [mesh.get_instance_id(), s, xf.basis.get_scale()]
	if _surf_cache.has(ckey):
		return _surf_cache[ckey]
	var out := {"ratio": 1.0, "share": 0.0}
	var arr := mesh.surface_get_arrays(s)
	var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX] if arr[Mesh.ARRAY_VERTEX] != null else PackedVector3Array()
	var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV] if arr[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
	var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	if uv.size() == v.size() and v.size() >= 3:
		var tris := (idx.size() if idx.size() > 0 else v.size()) / 3
		var stride := maxi(1, tris / 2000)
		var total := 0.0
		var bad := 0.0
		var ratio_sum := 0.0
		var collapsed := 0
		var counted := 0
		for t in range(0, tris, stride):
			var i0 := idx[t * 3] if idx.size() > 0 else t * 3
			var i1 := idx[t * 3 + 1] if idx.size() > 0 else t * 3 + 1
			var i2 := idx[t * 3 + 2] if idx.size() > 0 else t * 3 + 2
			var e1 := xf.basis * (v[i1] - v[i0])
			var e2 := xf.basis * (v[i2] - v[i0])
			var area := e1.cross(e2).length() * 0.5
			if area < 0.01:
				continue
			var d1 := uv[i1] - uv[i0]
			var d2 := uv[i2] - uv[i0]
			counted += 1
			var det := d1.x * d2.y - d1.y * d2.x
			if absf(det) < 1e-9:
				# Collapsed UVs: the whole triangle samples one texel.
				total += area
				bad += area
				ratio_sum += area * 50.0
				collapsed += 1
				continue
			# Metres per UV unit along u and v, from the surface-space edge frame.
			var l1 := e1.length()
			var dot := e1.dot(e2) / l1
			var h := sqrt(maxf(0.0, e2.length_squared() - dot * dot))
			# A world point is a*u + b*v with a, b the tangent vectors; their lengths are the density per axis.
			var a := (e1 * d2.y - e2 * d1.y) / det
			var b := (e2 * d1.x - e1 * d2.x) / det
			var la := a.length()
			var lb := b.length()
			var r := maxf(la, lb) / maxf(1e-6, minf(la, lb)) if h > 0.0 else 1.0
			total += area
			if r > STRETCH_RATIO:
				bad += area
				ratio_sum += area * r
		var longest := mesh.get_aabb().get_longest_axis_size() * maxf(xf.basis.get_scale().x, maxf(xf.basis.get_scale().y, xf.basis.get_scale().z))
		if counted > 0 and collapsed == counted and longest < 12.0:
			# Every triangle of a prop is one point of the texture: the Kenney palette layout (one colour per face, e.g. tree-tall's 254
			# of 254 triangles), which is how the source asset is authored. Any partial collapse, or a collapsed world surface, still reports.
			out = {"ratio": 1.0, "share": 0.0, "palette": true}
		elif total > 0.0 and bad > 0.0:
			out = {"ratio": ratio_sum / bad, "share": bad / total}
		elif total > 0.0:
			out = {"ratio": 1.0, "share": 0.0}
	_surf_cache[ckey] = out
	return out


func _flag(kind: String, detail: String, info: Dictionary) -> void:
	var key := "%s|%s|%s" % [kind, info.get("texture", info.get("colour", "")), info.get("material", "")]
	if not _flags.has(key):
		_flags[key] = {"kind": kind, "detail": detail, "count": 0, "first": info, "nodes": []}
	var f: Dictionary = _flags[key]
	f.count += 1
	if (f.nodes as Array).size() < 5:
		(f.nodes as Array).append(info.node)


func _report(id: String, source: String, samples: int, cov: float, stops: int, frames: int, spawns: int) -> Dictionary:
	var counts := {}
	var list: Array = []
	for f in _flags.values():
		counts[f.kind] = int(counts.get(f.kind, 0)) + int(f.count)
		list.append(f)
	return {
		"map": id, "walkable_source": source, "walkable_samples": samples, "seen_samples": _seen_pts.size(),
		"coverage_pct": snappedf(cov, 0.1), "stops": stops, "frames": frames, "spawns": spawns,
		"meshes_swept": _swept.size(), "flag_counts": counts, "flags": list, "step_m": _step, "eye_m": _eye,
	}

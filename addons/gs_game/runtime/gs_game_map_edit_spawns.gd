class_name GSGameMapEditSpawns
extends RefCounted

## The spawn-override data model for a game that has no spawn director of its own: F9 works on any game that can list its player spawn points.
##
## The game hands over [member base_fn] (the map's own points) and reads the result back with [method spawn_list]; the `spawn` profile (GameSpice Spawn's [GSSpawnOverrides], one per map id, saved on the server tier) holds the admin's edits: moved, turned, disabled or removed points, and new `authored` ones. Use: [method make], [method register] before the workbench starts, [method attach] once it has an api, then spawn from [method spawn_list] instead of the raw list.

const KIND := "spawn"

## Callable(map_id: String) -> Array of {id: String, pos: Vector3, yaw: float, team: String}: the map's own spawn points.
var base_fn: Callable = Callable()
## Callable() -> String: the running map's id.
var map_id_fn: Callable = Callable()
var game_id := ""
var spawn_set: GSProfileSet = null
var mode: GSGameMapEditMode = null
## Callable(map_id: String): the saved points changed; a game that cached its spawns reads them again.
var applied_fn: Callable = Callable()
var _base_y := 0.0


## A model for [param p_game] whose map points come from [param p_base_fn] (see [member base_fn]) and whose running map id from [param p_map_id_fn].
static func make(p_game: String, p_map_id_fn: Callable, p_base_fn: Callable) -> GSGameMapEditSpawns:
	var m := GSGameMapEditSpawns.new()
	m.game_id = p_game
	m.map_id_fn = p_map_id_fn
	m.base_fn = p_base_fn
	m.spawn_set = GSSpawnOverrides.make_set(p_game)
	return m


## Adds the spawn set to [param wb]; before [method GSGameWorkbench.start].
func register(wb: GSGameWorkbench) -> void:
	if wb != null and spawn_set != null:
		wb.add_set(spawn_set, "Spawn points (per map)")


## The points of a box-world style map doc (`spawns: {side: [{at, yaw}]}`, GSMapBoxWorld's) for [method make]'s base_fn: [param sides] in team order, side i being team "i+1"; ids are "<side>_<n>".
static func doc_points(doc: Dictionary, sides: PackedStringArray) -> Array:
	var out: Array = []
	var spawns: Variant = doc.get("spawns", {})
	if not (spawns is Dictionary):
		return out
	for i in sides.size():
		var list: Variant = (spawns as Dictionary).get(sides[i], [])
		if not (list is Array):
			continue
		for n in (list as Array).size():
			var p: Variant = (list as Array)[n]
			if p is Dictionary and (p as Dictionary).has("at"):
				var at: Variant = (p as Dictionary)["at"]
				if at is Array and (at as Array).size() >= 3:
					out.append({"id": "%s_%d" % [sides[i], n], "pos": Vector3(float(at[0]), float(at[1]), float(at[2])), "yaw": float((p as Dictionary).get("yaw", 0.0)), "team": str(i + 1)})
	return out


## Where seat [param seat] of [param team] starts as `[position, yaw]`, from the edited list; more people than points stand in rings round them (GSMapBoxWorld.spawn's rule). Empty when the team has no enabled point, so the game falls back to the map's own.
func seat(team: String, seat_index: int, map_id: String = "") -> Array:
	var list := spawn_list(team, map_id)
	if list.is_empty():
		return []
	var base: Dictionary = list[seat_index % list.size()]
	var at: Vector3 = base["pos"]
	var lap := floori(float(seat_index) / float(list.size()))
	if lap > 0:
		var angle := float(lap) * 2.39996
		at += Vector3(cos(angle), 0.0, sin(angle)) * (1.1 * ceilf(float(lap) / 6.0))
	return [at, float(base["yaw"])]


## The map's sites with its layer and then the saved edits applied: removed points gone, authored ones added.
func sites(map_id: String = "") -> Array[GSSpawnSite]:
	if map_id.is_empty() and map_id_fn.is_valid():
		map_id = str(map_id_fn.call())
	var out: Array[GSSpawnSite] = []
	if not base_fn.is_valid():
		return out
	for p: Variant in base_fn.call(map_id):
		var d: Dictionary = p
		out.append(GSSpawnSite.point(StringName(str(d.get("id", ""))), d.get("pos", Vector3.ZERO), float(d.get("yaw", 0.0)), StringName(str(d.get("team", "")))))
	var layers := GSGameMapLayers.current(map_id)
	if layers != null:
		GSSpawnOverrides.apply(out, layers.layer.table(GSGameMapLayer.SPAWNS))
	if spawn_set != null and not map_id.is_empty() and spawn_set.has_id(map_id):
		var res := spawn_set.load_profile(map_id)
		if res.ok:
			var points: Variant = (res.value as GSProfile).get_value("points", {})
			GSSpawnOverrides.apply(out, points if points is Dictionary else {})
	return out


## The enabled spawn points for [param team] ("" = every team; a point with no team serves all) as {pos, yaw, team}; what a game spawns from.
func spawn_list(team: String = "", map_id: String = "") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for s: GSSpawnSite in sites(map_id):
		if not s.enabled:
			continue
		var t := String(s.team)
		if not team.is_empty() and not t.is_empty() and t != team:
			continue
		out.append({"pos": s.position, "yaw": s.yaw, "team": t})
	return out


## [method sites] as the editor's entries (id, pos, yaw, team, enabled, weight, tags).
func shown() -> Array:
	var out: Array = []
	var n := 0
	var y := 0.0
	for s: GSSpawnSite in sites():
		var e := GSSpawnOverrides.entry_of(s)
		e["id"] = String(s.id)
		out.append(e)
		y += s.position.y
		n += 1
	_base_y = y / float(n) if n > 0 else 0.0
	return out


## Builds F9 on [param host] for [param wb] (it needs the workbench's api: call it once that exists) and returns the mode; null without gs-workbench or an api. [param camera_fn] is a Camera3D, or with [param flat] a Camera2D. [param world_fn] returns the node the gizmos live under. [param ray_fn] is the game's own physics ray; unset, a ray into the world's physics space, then the plane at the points' height.
func attach(host: Node, wb: GSGameWorkbench, camera_fn: Callable, world_fn: Callable, ray_fn: Callable = Callable(), flat: bool = false, team_count: int = 2) -> GSGameMapEditMode:
	if host == null or wb == null or wb.api == null or not GSGameMapEditMode.available():
		return null
	if mode != null and is_instance_valid(mode):
		return mode
	var m := GSGameMapEditMode.new()
	m.name = "MapEdit"
	m.workbench = wb
	if flat:
		m.camera2d_fn = camera_fn
	else:
		m.camera_fn = camera_fn
	m.map_id_fn = map_id_fn
	m.shown_fn = shown
	m.world_fn = world_fn
	m.team_count = team_count
	m.ray_fn = ray_fn if ray_fn.is_valid() else _default_ray.bind(world_fn)
	m.typing_fn = func() -> bool: return GSGameWorkbench.text_has_focus(host.get_viewport().gui_get_focus_owner())  # hot-script: menu editor or admin tool, driven by input. Per-tick work here: WRITE IT IN RUST.
	host.add_child(m)
	mode = m
	var rt := wb.api.get("runtime") as GSProfileRuntime
	if rt != null:
		var live := func(kind: String, id: String, _rev: int) -> void:
			if kind == KIND and applied_fn.is_valid() and map_id_fn.is_valid() and id == str(map_id_fn.call()):
				applied_fn.call(id)
		rt.profile_changed.connect(live)
		m.tree_exiting.connect(func() -> void:
			if rt.profile_changed.is_connected(live):
				rt.profile_changed.disconnect(live))
	return m


## Waits for [param wb]'s api (the workbench starts in its host's own frame) and then [method attach]es; the one call a game makes after it adds the workbench.
func attach_when_ready(host: Node, wb: GSGameWorkbench, camera_fn: Callable, world_fn: Callable, ray_fn: Callable = Callable(), flat: bool = false, team_count: int = 2) -> void:
	for _i in 60:
		if wb == null or not is_instance_valid(wb) or not host.is_inside_tree():
			return
		if wb.api != null:
			attach(host, wb, camera_fn, world_fn, ray_fn, flat, team_count)
			return
		await host.get_tree().process_frame


func _default_ray(from: Vector3, dir: Vector3, world_fn: Callable) -> Dictionary:
	var world := world_fn.call() as Node3D if world_fn.is_valid() else null
	if world != null and world.is_inside_tree():
		var space := world.get_world_3d().direct_space_state
		var q := PhysicsRayQueryParameters3D.create(from, from + dir.normalized() * 400.0)
		var hit := space.intersect_ray(q)
		if not hit.is_empty():
			return {"position": hit["position"], "normal": hit["normal"]}
	if absf(dir.y) > 0.0001:
		var t := (_base_y - from.y) / dir.y
		if t > 0.0 and t < 400.0:
			return {"position": from + dir * t, "normal": Vector3.UP}
	return {}

extends RefCounted
## The map roam's walkable set (gs_game_map_roam.gd, by path: no class_name): only the floor a player can get to from a
## spawn, asked of the nav the bots walk (GSBotNav's polygons with its drop, hop, stitch and ladder edges). Two cells lying
## next to each other is not a way between them: that linked roofs and brush tops, and the camera stood out in the sky.

const BOT_LINKS := "res://addons/gs_bot/runtime/gs_bot_links.gd"
## The most a jump climbs from one island's rim to another's (a crouch jump).
const JUMP_RISE := 1.2
## Metres between the rim samples the drop and hop searches try.
const RIM_SPACING := 1.5
## Metres a spawn may be from the mesh and still count as standing on it.
const SPAWN_REACH := 3.0
## Metres over a floor where [method under_ground] starts looking: above the mesh's own error on a slope.
const UNDER_CLEAR := 0.9
## Metres up it looks for ground.
const SKY_REACH := 200.0
## Metres above and below a nav point its drawn floor may be.
const FLOOR_REACH := 0.6
## The name [code]GSMapTerrain.collider[/code] and the games give the terrain's CollisionShape3D.
const TERRAIN := &"Terrain"
## One-sided sheets looked through (awnings, tree cards) before giving up on finding the terrain.
const MAX_SHEETS := 16


## Adds to [param nav] the ways a player moves between its islands; [param ladders] are ladder volumes (AABB, world space),
## [param teleports] `{"box": AABB, "to": Vector3}`.
## Ride ids are GSBotLinks'. No edge limit: an edge left out is a place left out of the roam.
static func link(nav: Variant, ladders: Array, teleports: Array = []) -> void:
	nav.find_drops(2000000, 0.6, 24.0, RIM_SPACING, 0)
	nav.find_hops(4000000, 4.0, RIM_SPACING, 0)
	nav.find_stitches(6000000, 3.0, JUMP_RISE, 0)
	if ladders.is_empty() and teleports.is_empty():
		return
	var links: Variant = load(BOT_LINKS).new()
	links.drops = false
	for box: AABB in ladders:
		links.ladders.append({"box": box})
	for i in teleports.size():
		links.teleports.append({"entity": i, "box": teleports[i].box, "to": teleports[i].to})
	var _stats: Dictionary = links.join(nav)


## What [method connected] left out, for the report: `floor_samples` (all of [param cells]), `reached_pct`, `spawn_groups`
## (sets of spawns no way joins) and `cut_off`, the largest left-out islands with a point on each. Roofs belong there;
## rooms and streets do not: a door baked shut leaves a roam of the spawn rooms alone, and coverage of those reads 100 %.
static func left_out(cells: Dictionary, kept: Array, spawns: Array[Vector3], nav: Variant) -> Dictionary:
	var keep := {}
	for p: Vector3 in kept:
		keep[p] = true
	var islands := {}
	for p: Vector3 in cells.values():
		if not keep.has(p):
			var island: int = nav.island_at(p)
			if not islands.has(island):
				islands[island] = {"samples": 0, "at": [snappedf(p.x, 0.1), snappedf(p.y, 0.1), snappedf(p.z, 0.1)]}
			islands[island].samples += 1
	var rows := islands.values()
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.samples > b.samples)
	var groups: Array[Vector3] = []
	for s in spawns:
		var q: Vector3 = nav.closest(s)
		if q.distance_to(s) <= SPAWN_REACH and not groups.any(func(g: Vector3) -> bool: return _joined(nav, g, q) or _joined(nav, q, g)):
			groups.append(q)
	return {
		"floor_samples": cells.size(), "reached_pct": snappedf(100.0 * kept.size() / maxf(1.0, cells.size()), 0.1),
		"spawn_groups": groups.size(), "cut_off": rows.slice(0, 5),
	}


## The points of [param cells] a path leads to from a spawn. Paths are directed: a floor under a drop is kept, a roof
## nothing climbs to is not. With no spawn on the mesh, the floor reached from the largest island.
static func connected(cells: Dictionary, spawns: Array[Vector3], nav: Variant) -> Array:
	var from: Array[Vector3] = []
	for s in spawns:
		var q: Vector3 = nav.closest(s)
		if q.distance_to(s) <= SPAWN_REACH and not _reaches(nav, from, q):
			from.append(q)
	if from.is_empty():
		from.append(_largest_island_point(cells, nav))
	var out := []
	for key: Vector3i in cells:
		if _reaches(nav, from, cells[key]):
			out.append(cells[key])
	return out


## The points of [param cells] under the map's terrain ([constant TERRAIN]) with no ceiling of their own between. The terrain is one
## sheet, solid from above and open from beneath, so the links' rays pass up through it, and floor below it (a clip slab's top) reads
## as reached: gm_valley's camera stood there in the black. Other one-sided shapes hide nothing; a map's awnings can be part of the
## terrain too (rp_southside), so the caller keeps what [method drawn_floor] finds.
static func under_ground(cells: Array, space: PhysicsDirectSpaceState3D) -> Dictionary:
	var out := {}
	var up := PhysicsRayQueryParameters3D.new()
	var down := PhysicsRayQueryParameters3D.new()
	# A sheet that does collide from beneath is a ceiling like any other.
	up.hit_back_faces = true
	for p: Vector3 in cells:
		up.from = p + Vector3(0, UNDER_CLEAR, 0)
		up.to = p + Vector3(0, SKY_REACH, 0)
		var ceiling := space.intersect_ray(up)
		down.from = up.to if ceiling.is_empty() else (ceiling.position as Vector3) - Vector3(0, 0.05, 0)
		down.to = up.from
		for sheet in MAX_SHEETS:
			if down.from.y <= down.to.y:
				break
			var hit := space.intersect_ray(down)
			if hit.is_empty():
				break
			if _is_terrain(hit):
				out[p] = true
				break
			down.from = (hit.position as Vector3) - Vector3(0, 0.05, 0)
	return out


## The points of [param cells] with a visible surface of [param meshes] at the floor: a pavement is drawn, a clip slab is not.
static func drawn_floor(cells: Array, meshes: Array[MeshInstance3D]) -> Dictionary:
	var out := {}
	for mi in meshes:
		if not is_instance_valid(mi) or not mi.is_visible_in_tree():
			continue
		var box := (mi.global_transform * mi.get_aabb()).grow(FLOOR_REACH)
		var to_mesh := mi.global_transform.affine_inverse()
		var tris: TriangleMesh = null
		for p: Vector3 in cells:
			if out.has(p) or not box.has_point(p):
				continue
			if tris == null:
				tris = mi.mesh.generate_triangle_mesh()
				if tris == null:
					break
			if not tris.intersect_segment(to_mesh * (p + Vector3(0, FLOOR_REACH, 0)), to_mesh * (p - Vector3(0, FLOOR_REACH, 0))).is_empty():
				out[p] = true
	return out


static func _is_terrain(hit: Dictionary) -> bool:
	var body := hit.collider as CollisionObject3D
	if body == null:
		return false
	var shape := body.shape_owner_get_owner(body.shape_find_owner(hit.shape)) as Node
	return shape != null and shape.name == TERRAIN


## Up to [param count] of [param points] evenly through the list, as [x, y, z], for the report.
static func spread(points: Array, count: int) -> Array:
	var out := []
	for i in mini(count, points.size()):
		var p: Vector3 = points[i * points.size() / mini(count, points.size())]
		out.append([snappedf(p.x, 0.01), snappedf(p.y, 0.01), snappedf(p.z, 0.01)])
	return out


## Asked of the islands ([method GSBotNav.joined]) where the nav has them: the path search stops after a few thousand polygons,
## so on a large map it calls far floor unreachable, and it costs a search per cell.
static func _reaches(nav: Variant, from: Array[Vector3], to: Vector3) -> bool:
	for a in from:
		if _joined(nav, a, to):
			return true
	return false


static func _joined(nav: Variant, a: Vector3, to: Vector3) -> bool:
	return a.distance_to(to) < 1.0 or (nav.joined(a, to) if nav.has_method("joined") else nav.path_length(a, to) < INF)


static func _largest_island_point(cells: Dictionary, nav: Variant) -> Vector3:
	var count := {}
	var point := {}
	var best := -1
	for p: Vector3 in cells.values():
		var island: int = nav.island_at(p)
		count[island] = int(count.get(island, 0)) + 1
		point[island] = p
		if best == -1 or count[island] > count[best]:
			best = island
	return point[best]

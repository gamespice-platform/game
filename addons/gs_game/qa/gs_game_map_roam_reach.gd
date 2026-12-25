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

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


## Adds to [param nav] the ways a player moves between its islands; [param ladders] are ladder volumes (AABB, world space).
## Ride ids are GSBotLinks'. No edge limit: an edge left out is a place left out of the roam.
static func link(nav: Variant, ladders: Array) -> void:
	nav.find_drops(2000000, 0.6, 24.0, RIM_SPACING, 0)
	nav.find_hops(4000000, 4.0, RIM_SPACING, 0)
	nav.find_stitches(6000000, 3.0, JUMP_RISE, 0)
	if not ladders.is_empty():
		var _links: Variant = load(BOT_LINKS).link_ladders(nav, ladders)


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
	var by_island: bool = nav.has_method("joined")
	for a in from:
		if a.distance_to(to) < 1.0 or (nav.joined(a, to) if by_island else nav.path_length(a, to) < INF):
			return true
	return false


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

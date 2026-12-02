extends RefCounted

## Where real-match's behind-right and opponent cameras stand (docs/real-match.md): a spring arm from the player toward each candidate spot that
## stops short of the map's colliders and other bodies, then a sight check against what is drawn but not solid to physics (another
## player's head, a tree's crown). The first candidate that is clear both ways wins; with none fully clear, the first the spring arm keeps
## long enough. Preloaded by path, no class_name. Tool-only: no API level.

## The camera's own size for the spring arm, and the gap it keeps from what it stops against (metres).
const RADIUS := 0.3
const MARGIN := 0.15
## Drawn instances larger than this on their longest side are the map itself (terrain, a sky, a building's shell), not an obstruction.
const SMALL := 20.0
## The share of its length an arm may lose and still count as whole.
const WHOLE := 0.85
## How far below a camera spot the ground may lie: with none within it the spot hangs past the map's edge (over the sea, beyond a wall).
const DROP := 8.0


## Whether [param point] lies in any of [param boxes].
static func occupied(point: Vector3, boxes: Array[AABB]) -> bool:
	for b in boxes:
		if b.has_point(point):
			return true
	return false


## Whether the segment [param from] to [param to] crosses any of [param boxes].
static func segment_hits(from: Vector3, to: Vector3, boxes: Array[AABB]) -> bool:
	for b in boxes:
		if b.has_point(from) or b.has_point(to) or b.intersects_segment(from, to) != null:
			return true
	return false


## The drawn instances around the line from [param target] to [param at], as world boxes grown by RADIUS (a body that close is cut by the
## near plane), leaving out [param skip]'s own meshes, the map's
## big pieces and anything that encloses the target (the room the player stands in).
static func drawn_boxes(world: World3D, target: Vector3, at: Vector3, skip: Node) -> Array[AABB]:
	var out: Array[AABB] = []
	if world == null:
		return out
	var ids: Array = []
	var reach := 0.5 + RADIUS
	ids.append_array(RenderingServer.instances_cull_aabb(AABB(at - Vector3.ONE * reach, Vector3.ONE * reach * 2.0), world.scenario))
	ids.append_array(RenderingServer.instances_cull_ray(target, at, world.scenario))
	var seen := {}
	for id: int in ids:
		if seen.has(id):
			continue
		seen[id] = true
		var gi := instance_from_id(id) as GeometryInstance3D
		if gi == null or not gi.is_visible_in_tree():
			continue
		if skip != null and (gi == skip or skip.is_ancestor_of(gi)):
			continue
		var box := gi.global_transform * gi.get_aabb()
		if box.get_longest_axis_size() > SMALL or box.has_point(target):
			continue
		out.append(box.grow(RADIUS))
	return out


## The spring arm: the furthest point from [param target] toward [param spot] that a sphere of RADIUS reaches without touching a collider
## (other than [param exclude]), kept MARGIN short of it.
static func arm(space: PhysicsDirectSpaceState3D, target: Vector3, spot: Vector3, exclude: Array[RID]) -> Vector3:
	var motion := spot - target
	if motion.length() < 0.01:
		return spot
	var shape := SphereShape3D.new()
	shape.radius = RADIUS
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = Transform3D(Basis(), target)
	q.motion = motion
	q.exclude = exclude
	var safe := space.cast_motion(q)
	var frac := 1.0 if safe.is_empty() else float(safe[0])
	if frac >= 1.0:
		return spot
	return target + motion * maxf(0.0, frac - MARGIN / motion.length())


## Picks the spot for a camera looking at [param target]: {"at", "index", "clear"} for the first of [param spots] that the spring arm keeps
## whole (WHOLE of its length) with nothing drawn in the way and ground below (over_ground), else the first clear one it keeps at least [param min_len] from the target,
## else the first it keeps long enough ("clear" false), else the longest arm. A whole arm wins over a cut one: a camera stopped half a metre
## from a cliff shows the cliff magnified across half the frame.
static func choose(me: Node3D, target: Vector3, spots: Array[Vector3], min_len: float) -> Dictionary:
	var space := me.get_world_3d().direct_space_state
	var world := me.get_world_3d()
	var exclude := body_rids(me)
	var clear := {}
	var fallback := {}
	var longest := {}
	for i in spots.size():
		var at := arm(space, target, spots[i], exclude)
		var length := at.distance_to(target)
		if longest.is_empty() or length > float(longest.length):
			longest = {"at": at, "index": i, "clear": false, "length": length}
		if length < min_len:
			continue
		var boxes := drawn_boxes(world, target, at, me)
		if over_ground(space, at, exclude) and not occupied(at, boxes) and not segment_hits(at, target, boxes):
			if length >= WHOLE * spots[i].distance_to(target):
				return {"at": at, "index": i, "clear": true, "length": length}
			if clear.is_empty():
				clear = {"at": at, "index": i, "clear": true, "length": length}
		elif fallback.is_empty():
			fallback = {"at": at, "index": i, "clear": false, "length": length}
	if not clear.is_empty():
		return clear
	return fallback if not fallback.is_empty() else longest


## The longest spring arm from [param target] out along [param count] headings round it, [param out] metres away and [param up] above:
## {"at", "index", "clear": false, "length"}. The last resort when every planned spot is cut to inside the player's own head (a cabin,
## a corridor): the open way along the room still shows the player.
static func widest(me: Node3D, target: Vector3, out: float, up: float, count: int = 8) -> Dictionary:
	var space := me.get_world_3d().direct_space_state
	var exclude := body_rids(me)
	var best := {}
	for i in count:
		var a := TAU * float(i) / float(count)
		var at := arm(space, target, target + Vector3(sin(a) * out, up, cos(a) * out), exclude)
		var length := at.distance_to(target)
		if best.is_empty() or length > float(best.length):
			best = {"at": at, "index": i, "clear": false, "length": length}
	return best


## Whether a collider lies within DROP below [param at].
static func over_ground(space: PhysicsDirectSpaceState3D, at: Vector3, exclude: Array[RID]) -> bool:
	var q := PhysicsRayQueryParameters3D.create(at, at + Vector3.DOWN * DROP)
	q.exclude = exclude
	return not space.intersect_ray(q).is_empty()


## [param me]'s own colliders, left out of every query.
static func body_rids(me: Node) -> Array[RID]:
	var out: Array[RID] = []
	if me is CollisionObject3D:
		out.append((me as CollisionObject3D).get_rid())
	for c: Node in me.find_children("*", "CollisionObject3D", true, false):
		out.append((c as CollisionObject3D).get_rid())
	return out

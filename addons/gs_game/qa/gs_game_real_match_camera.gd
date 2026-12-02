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
## The room a camera needs on every side to not press into terrain (a cliff, a wall, a slope under it): shorter and the spot is a last choice.
const ROOM := 0.8
## A glide from last frame's offset to the chosen one is skipped under this distance (metres, times the body scale): nothing to smooth.
const GLIDE_MIN := 0.8
## How far (radians seen from above) the previous camera spot may lie from the first planned spot and still be kept by choose().
const KEEP_ANGLE := 1.9


## Whether the player moved from [param last] to [param now] by more than [param limit] in one frame, in any direction (a fall into
## the kill plane or water is purely vertical, which the route's flat-move check never sees). INF [param last] is no previous frame.
static func teleported(last: Vector3, now: Vector3, limit: float) -> bool:
	return last != Vector3.INF and last.distance_to(now) > limit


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


## Picks the spot for a camera looking at [param target]: {"at", "index", "clear", "length"} for the best of [param spots], the first of the
## best tier: 0 the arm is whole (WHOLE of its length), nothing drawn is in the way, ground lies below and ROOM is free on every side; 1 the same
## with an arm the map cuts short but at least [param min_len] long; 2 whole but pressed against terrain; 3 cut and pressed; then ("clear" false)
## the first the arm keeps long enough, else the longest arm. A whole arm wins over a cut one (a camera stopped half a metre from a cliff shows the
## cliff magnified across half the frame), and one with room around it wins over one pressed into a slope or a wall.
##
## [param prev_off] (the camera's offset from the target last frame, INF for none) gives hysteresis: a road that hugs a cliff leaves every fresh
## heading in a different tier from one frame to the next, and taking the best each frame pops the camera from side to side. The previous
## spot stays when it is still clear and no more than one tier worse than the best, within KEEP_ANGLE of the first spot's heading (so a turn
## of the player still brings the camera round); its "index" is the spot nearest its heading and "kept" is true.
static func choose(me: Node3D, target: Vector3, spots: Array[Vector3], min_len: float, prev_off: Vector3 = Vector3.INF) -> Dictionary:
	var space := me.get_world_3d().direct_space_state
	var world := me.get_world_3d()
	var exclude := body_rids(me)
	var tiers: Array[Dictionary] = [{}, {}, {}, {}]
	var fallback := {}
	var longest := {}
	var prev_tier := -1
	var prev_pick := {}
	if prev_off != Vector3.INF and not spots.is_empty() and heading_angle(prev_off, spots[0] - target) <= KEEP_ANGLE:
		var prev_at := arm(space, target, target + prev_off, exclude)
		var prev_len := prev_at.distance_to(target)
		var prev_boxes := drawn_boxes(world, target, prev_at, me)
		if prev_len >= min_len and over_ground(space, prev_at, exclude) and not occupied(prev_at, prev_boxes) and not segment_hits(prev_at, target, prev_boxes):
			var whole := prev_len >= WHOLE * prev_off.length()
			var roomy := room(space, prev_at, exclude) >= ROOM
			prev_tier = (0 if whole else 1) if roomy else (2 if whole else 3)
			var near := 0
			for j in spots.size():
				if heading_angle(prev_off, spots[j] - target) < heading_angle(prev_off, spots[near] - target):
					near = j
			prev_pick = {"at": prev_at, "index": near, "clear": true, "length": prev_len, "kept": true}
	for i in spots.size():
		var at := arm(space, target, spots[i], exclude)
		var length := at.distance_to(target)
		if longest.is_empty() or length > float(longest.length):
			longest = {"at": at, "index": i, "clear": false, "length": length}
		if length < min_len:
			continue
		var boxes := drawn_boxes(world, target, at, me)
		if over_ground(space, at, exclude) and not occupied(at, boxes) and not segment_hits(at, target, boxes):
			var whole := length >= WHOLE * spots[i].distance_to(target)
			var roomy := room(space, at, exclude) >= ROOM
			var tier := (0 if whole else 1) if roomy else (2 if whole else 3)
			if tiers[tier].is_empty():
				tiers[tier] = {"at": at, "index": i, "clear": true, "length": length}
			if tier == 0 and prev_tier != 0:
				break
		elif fallback.is_empty():
			fallback = {"at": at, "index": i, "clear": false, "length": length}
	var best_tier := -1
	for t in 4:
		if not tiers[t].is_empty():
			best_tier = t
			break
	if prev_tier >= 0 and (best_tier < 0 or prev_tier <= best_tier + 1):
		return prev_pick
	if best_tier >= 0:
		return tiers[best_tier]
	return fallback if not fallback.is_empty() else longest


## The angle (radians) between two offsets seen from above; 0 when either has no horizontal part.
static func heading_angle(a: Vector3, b: Vector3) -> float:
	var h1 := Vector2(a.x, a.z)
	var h2 := Vector2(b.x, b.z)
	if h1.length_squared() < 1e-6 or h2.length_squared() < 1e-6:
		return 0.0
	return absf(h1.angle_to(h2))


## The camera's spot for this frame: [param want] (from [method choose]) reached from last frame's offset [param prev_off] (the camera's
## position minus the target's) in half steps, so a side change or a pulled-in arm glides instead of teleporting. The halfway spot is used only
## when it is itself usable (a whole arm, ground below, half of ROOM around it, nothing drawn in the way: a step beside a cliff may be tighter than the goal); otherwise [param want] cuts at once. A first
## frame (prev_off INF) and a small change take [param want].
static func glide(me: Node3D, target: Vector3, prev_off: Vector3, want: Vector3, scale: float = 1.0) -> Vector3:
	var want_off := want - target
	if prev_off == Vector3.INF or prev_off.distance_to(want_off) < GLIDE_MIN * scale:
		return want
	var at := target + prev_off.lerp(want_off, 0.5)
	var space := me.get_world_3d().direct_space_state
	var exclude := body_rids(me)
	if arm(space, target, at, exclude).distance_to(at) > 0.01 or not over_ground(space, at, exclude) or room(space, at, exclude) < ROOM * 0.5:
		return want
	var boxes := drawn_boxes(me.get_world_3d(), target, at, me)
	if occupied(at, boxes) or segment_hits(at, target, boxes):
		return want
	return at


## The nearest collider to [param at] along the four sides, up and down, up to ROOM (so a result of ROOM means open all round).
static func room(space: PhysicsDirectSpaceState3D, at: Vector3, exclude: Array[RID]) -> float:
	var nearest := ROOM
	for dir: Vector3 in [Vector3.LEFT, Vector3.RIGHT, Vector3.FORWARD, Vector3.BACK, Vector3.UP, Vector3.DOWN]:
		var q := PhysicsRayQueryParameters3D.create(at, at + dir * ROOM)
		q.exclude = exclude
		var hit := space.intersect_ray(q)
		if not hit.is_empty():
			nearest = minf(nearest, at.distance_to(hit.position as Vector3))
	return nearest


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

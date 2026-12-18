extends RefCounted

## Where real-match's behind-right and opponent cameras stand (docs/real-match.md): a spring arm from the player toward each candidate spot that stops short of colliders and bodies, then a sight check against what is drawn but not solid (another player's head, a tree's crown).
## The first candidate clear both ways wins; with none, the first the arm keeps long enough. Preloaded by path, no class_name. Tool-only: no API level.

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
## How far (radians) the previous spot's elevation over the target may differ from the first planned spot's and still be kept: a spot
## raised once past an obstacle must not hold the camera overhead for the rest of the clip (heading alone never let it come back down).
const KEEP_RISE := 0.2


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


## Picks the spot for a camera looking at [param target]: {"at", "index", "clear", "length"} for the best of [param spots], the first of the best tier: 0 whole arm, nothing drawn in the way, ground below, ROOM free on every side; 1 the same with an arm the map cuts short but at least [param min_len] long;
## 2 whole but pressed against terrain; 3 cut and pressed; then ("clear" false) the first long enough, else the longest. A whole arm beats a cut one, and room around beats a slope or wall. [param prev_off] (INF for none) gives hysteresis: the previous spot stays while clear and no more than one tier worse
## than the best, within [param keep_angle] (KEEP_ANGLE by default) of the first spot's heading and KEEP_RISE of its elevation; its "index" is the spot nearest its heading and "kept" is true.
static func choose(me: Node3D, target: Vector3, spots: Array[Vector3], min_len: float, prev_off: Vector3 = Vector3.INF, keep_angle: float = KEEP_ANGLE) -> Dictionary:
	var space := me.get_world_3d().direct_space_state
	var world := me.get_world_3d()
	var exclude := body_rids(me)
	var tiers: Array[Dictionary] = [{}, {}, {}, {}]
	var fallback := {}
	var longest := {}
	var prev_tier := -1
	var prev_pick := {}
	if prev_off != Vector3.INF and not spots.is_empty() and heading_angle(prev_off, spots[0] - target) <= keep_angle \
			and absf(elevation(prev_off) - elevation(spots[0] - target)) <= KEEP_RISE:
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


## The angle (radians) of [param off] above the horizontal.
static func elevation(off: Vector3) -> float:
	return atan2(off.y, Vector2(off.x, off.z).length())


## The angle (radians) between two offsets seen from above; 0 when either has no horizontal part.
static func heading_angle(a: Vector3, b: Vector3) -> float:
	var h1 := Vector2(a.x, a.z)
	var h2 := Vector2(b.x, b.z)
	if h1.length_squared() < 1e-6 or h2.length_squared() < 1e-6:
		return 0.0
	return absf(h1.angle_to(h2))


## The camera's spot for this frame: [param want] (from [method choose]) reached from last frame's offset [param prev_off] in half steps, so a side change or a pulled-in arm glides instead of teleporting. The halfway spot is used only when it is itself usable
## (a whole arm, ground below, half of ROOM around it, nothing drawn in the way); otherwise [param want] cuts at once. A first frame (prev_off INF) and a small change take [param want].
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


## The least distance (metres, times the body scale) an outside camera keeps from the player's chest, and the most its position may move in
## one frame (metres, times the body scale): a spot flipping from far to point-blank (lmg D4: one frame at the player's face) glides instead.
const MIN_DISTANCE := 1.2
const MAX_STEP := 0.35


## The first point on the line of sight from [param from] (the chest) to [param to] (the camera) that a collider of the map (not
## [param exclude]) or a drawn box of [param boxes] covers; INF when the view is clear.
static func sight_hit(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, exclude: Array[RID], boxes: Array[AABB] = []) -> Vector3:
	var q := PhysicsRayQueryParameters3D.create(from, to)
	q.exclude = exclude
	var hit := space.intersect_ray(q)
	var best := Vector3.INF if hit.is_empty() else hit.position as Vector3
	for b in boxes:
		var p: Variant = b.intersects_segment(from, to)
		if p != null and (best == Vector3.INF or from.distance_to(p as Vector3) < from.distance_to(best)):
			best = p as Vector3
	return best


## [param off] stepped from [param prev_off] by at most [param max_step] (INF prev_off: no limit) and held at least [param min_dist] from the
## target (an offset with no length goes up and back).
static func limit_move(prev_off: Vector3, off: Vector3, min_dist: float, max_step: float) -> Vector3:
	var out := off
	if prev_off != Vector3.INF and prev_off.distance_to(off) > max_step:
		out = prev_off + (off - prev_off).normalized() * max_step
	if out.length() < min_dist:
		out = (out if out.length() > 0.01 else Vector3(0.0, 0.3, 0.4)).normalized() * min_dist
	return out


## Makes the outside camera at [param at] (world) safe to show: its line of sight from [param target] is clear, it is no nearer than
## MIN_DISTANCE and it moved no further than MAX_STEP from last frame's offset [param prev_off] (both times [param scale]). A blocked view is
## pulled in to just before the hit; with that nearer than the minimum the first of [param spots] with a clear view takes over; failing both
## the pulled-in camera stays at the minimum. The pull-in itself may exceed the step (a wall must not hide the player for the frames a
## glide takes). Returns the world position.
static func refine(me: Node3D, target: Vector3, prev_off: Vector3, at: Vector3, spots: Array[Vector3], scale: float = 1.0) -> Vector3:
	var space := me.get_world_3d().direct_space_state
	var exclude := body_rids(me)
	var min_dist := MIN_DISTANCE * scale
	var step := MAX_STEP * scale
	var want := at
	var boxes := drawn_boxes(me.get_world_3d(), target, at, me)
	var hit := sight_hit(space, target, want, exclude, boxes)
	if hit != Vector3.INF:
		var dir := (want - target).normalized()
		var pulled := target + dir * maxf(0.0, hit.distance_to(target) - (RADIUS + MARGIN))
		if pulled.distance_to(target) >= min_dist:
			want = pulled
		else:
			var swung := false
			for sp in spots:
				var sp_boxes := drawn_boxes(me.get_world_3d(), target, sp, me)
				if sp.distance_to(target) >= min_dist and sight_hit(space, target, sp, exclude, sp_boxes) == Vector3.INF:
					want = sp
					swung = true
					break
			if not swung:
				want = pulled
	var off := limit_move(prev_off, want - target, min_dist, step)
	# The gentle step may itself cross what the jump avoided: a blocked step is pulled in along its own line.
	var stepped := target + off
	var again := sight_hit(space, target, stepped, exclude, drawn_boxes(me.get_world_3d(), target, stepped, me))
	if again != Vector3.INF:
		return target + off.normalized() * maxf(min_dist, again.distance_to(target) - (RADIUS + MARGIN))
	return stepped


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


## The opponent camera's front hemisphere: at most this many degrees of heading from the way the player faces, and at most this many above
## the horizontal (real-match judges saw it behind the player, against a wall, and overhead looking straight down: launcher, lmg, revolver D5).
const FRONT_YAW := 70.0
const FRONT_ELEVATION := 35.0
## The front spots: distances (metres, times the body scale) tried far to near, and headings off straight ahead (degrees) tried in order,
## all at eye height, then one raised spot at the far distance. Every one lies in the hemisphere above; none is behind or overhead.
const FRONT_DISTANCES: Array[float] = [3.5, 2.6, 1.9, 1.4]
const FRONT_YAWS: Array[float] = [0.0, 25.0, -25.0, 50.0, -50.0, 70.0, -70.0]
const FRONT_EYE := 1.6
const FRONT_HIGH := 2.6
## The room a player needs ahead of the muzzle before filming starts (metres, times the body scale); a wall nearer presses the gun into it.
const CLEAR_AHEAD := 1.2
## A frame's mean colour may move this much per channel between samples and the view still counts as settled (auto exposure, a reflection
## probe or sky not ready yet drifts further), and how many samples in a row must agree.
const SETTLE_TOLERANCE := 0.008
const SETTLE_SAMPLES := 3


## The unit horizontal direction a view yaw faces (the yaw is about +Y, as real-match's _view_yaw gives it).
static func facing(yaw: float) -> Vector3:
	return Basis(Vector3.UP, yaw) * Vector3(0.0, 0.0, -1.0)


## Whether the offset [param off] from the player lies in the front hemisphere of a player facing [param yaw]: within [param max_yaw] degrees of
## his heading and no more than [param max_elev] degrees above the horizontal. An offset straight overhead has no heading, so it is not in front.
static func in_front(off: Vector3, yaw: float, max_yaw: float = FRONT_YAW + 0.5, max_elev: float = FRONT_ELEVATION) -> bool:
	var flat := Vector3(off.x, 0.0, off.z)
	if flat.length() < 0.05:
		return false
	var f := facing(yaw)
	if rad_to_deg(flat.normalized().angle_to(f)) > max_yaw:
		return false
	return rad_to_deg(elevation(off)) <= max_elev


## The candidate spots for the opponent camera of a player standing at [param feet] facing [param yaw], all in his front hemisphere.
static func front_spots(feet: Vector3, yaw: float, scale: float = 1.0) -> Array[Vector3]:
	var out: Array[Vector3] = []
	var turn := Basis(Vector3.UP, yaw)
	for d in FRONT_DISTANCES:
		for y in FRONT_YAWS:
			out.append(feet + Vector3(0.0, FRONT_EYE * scale, 0.0) + turn * Basis(Vector3.UP, deg_to_rad(y)) * Vector3(0.0, 0.0, -d * scale))
	out.append(feet + Vector3(0.0, FRONT_HIGH * scale, 0.0) + turn * Vector3(0.0, 0.0, -FRONT_DISTANCES[0] * scale))
	return out


## The opponent spot: the best of [method front_spots] by [method choose] (a whole, roomy arm first, then shorter ones; when none is
## clear the first or longest, which is still in front), last frame's offset [param prev_off] kept only while it is itself in front of
## the current facing. {"at", "index", "clear", "length"}; "at" is always within the front hemisphere of [param target].
static func front_pick(me: Node3D, target: Vector3, feet: Vector3, yaw: float, scale: float, prev_off: Vector3, keep_angle: float) -> Dictionary:
	var spots := front_spots(feet, yaw, scale)
	var prev := prev_off if prev_off != Vector3.INF and in_front(prev_off, yaw) else Vector3.INF
	return choose(me, target, spots, 1.0 * scale, prev, keep_angle)


## Whether a horizontal ray from [param from] along [param dir] runs at least [param need] metres before it meets a collider.
static func clear_ahead(space: PhysicsDirectSpaceState3D, from: Vector3, dir: Vector3, need: float, exclude: Array[RID]) -> bool:
	var q := PhysicsRayQueryParameters3D.create(from, from + dir.normalized() * need)
	q.exclude = exclude
	return space.intersect_ray(q).is_empty()


## The horizontal heading nearest [param forward] (of [param count] round the player) with [param need] metres of open ground ahead of
## [param from]; with none, the one with the most room. Used to turn a player off the wall he spawned against.
static func open_heading(space: PhysicsDirectSpaceState3D, from: Vector3, forward: Vector3, need: float, exclude: Array[RID], count: int = 16) -> Vector3:
	var best := forward
	var best_angle := INF
	var longest := -1.0
	var longest_dir := forward
	for k in count:
		var d := Basis(Vector3.UP, TAU * float(k) / float(count)) * forward
		var q := PhysicsRayQueryParameters3D.create(from, from + d * need * 3.0)
		q.exclude = exclude
		var hit := space.intersect_ray(q)
		var free := need * 3.0 if hit.is_empty() else from.distance_to(hit.position as Vector3)
		if free > longest:
			longest = free
			longest_dir = d
		if free >= need and absf(forward.angle_to(d)) < best_angle:
			best_angle = absf(forward.angle_to(d))
			best = d
	return best if best_angle < INF else longest_dir


## A frame's mean colour, from a copy shrunk to a handful of pixels (so a bright lamp or a dark corner does not decide it).
static func mean_color(img: Image) -> Color:
	if img == null or img.is_empty():
		return Color(-1.0, -1.0, -1.0)
	var small := img.duplicate() as Image
	small.resize(8, 5, Image.INTERPOLATE_BILINEAR)
	var sum := Color(0, 0, 0, 0)
	for y in small.get_height():
		for x in small.get_width():
			var c := small.get_pixel(x, y)
			sum += Color(c.r, c.g, c.b, 0.0)
	var n := float(small.get_width() * small.get_height())
	return Color(sum.r / n, sum.g / n, sum.b / n)


## Whether the last [param need] colours of [param history] agree within [param tol] per channel: the scene is lit and still (auto exposure,
## the sky and reflection probes have caught up). A colour with a negative channel is no sample (no renderer): never settled by itself.
static func settled(history: Array[Color], tol: float = SETTLE_TOLERANCE, need: int = SETTLE_SAMPLES) -> bool:
	if history.size() < need:
		return false
	var tail := history.slice(history.size() - need)
	for c in tail:
		if c.r < 0.0:
			return false
	for i in range(1, tail.size()):
		if absf(tail[i].r - tail[i - 1].r) > tol or absf(tail[i].g - tail[i - 1].g) > tol or absf(tail[i].b - tail[i - 1].b) > tol:
			return false
	return true

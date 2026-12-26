extends RefCounted
## The map roam's camera plan (gs_game_map_roam.gd, by path: no class_name, so no consumer needs a re-import): which shots see the most of
## the walkable samples. Spawns and chokepoints that see each other share one spin and spins take at most SPIN_SHARE of the frames; every
## other frame goes to the view that shows the most samples nothing showed yet, until TARGET of them are seen, no view adds anything worth
## a frame, or the frames are used up. Reads the roam's `_spin`, `_step`, `_max_frames`, `_space`, `_cam`, `_eye_pos`, `_off_ledges` and `_clear`.

const VIEWS := preload("res://addons/gs_game/qa/gs_game_map_roam_views.gd")
## Share of the samples after which the plan is done.
const TARGET := 0.97
## `_max_frames` holds for a map this many samples large; a larger one gets frames in proportion, up to MAX_SCALE times.
const SCALE_SAMPLES := 2500.0
const MAX_SCALE := 3.0
const SPIN_SHARE := 0.34
## Spin stops within this distance and in sight of each other are one.
const SPIN_APART := 10.0
const YAWS := 8
## Upper bounds of the visibility pass: samples looked at and stands tried. Coverage itself is always counted over every sample.
const PLAN_SAMPLES := 4000
const PLAN_STANDS := 500


static func budget(max_frames: int, samples: int) -> int:
	return roundi(max_frames * clampf(samples / SCALE_SAMPLES, 1.0, MAX_SCALE))


## The shots, `{pos, yaw, kind, stop}`, in walking order. [param spins]: `{pos, kind}` floor points to look around at.
static func plan(roam: Object, samples: PackedVector3Array, spins: Array[Dictionary]) -> Array[Dictionary]:
	var limit := budget(int(roam._max_frames), samples.size())
	var dropped := 0
	var seen := {}
	var targets := _thin(samples)
	var stops: Array[Dictionary] = []
	for s in _apart(roam, spins, int(limit * SPIN_SHARE / maxf(1.0, float(roam._spin)))):
		var eye: Vector3 = roam._eye_pos(s.pos)
		var yaws: Array[float] = []
		var sees := _visible(roam, eye, targets)
		for k in int(roam._spin):
			var yaw := TAU * k / float(roam._spin)
			if VIEWS.void_view(roam, eye, yaw):
				dropped += 1
				continue
			yaws.append(yaw)
			for i in _framed(roam, eye, yaw, targets, sees):
				seen[i] = true
		if not yaws.is_empty():
			stops.append({"pos": eye, "yaws": yaws, "kind": s.kind})
	var used := 0
	for s in stops:
		used += (s.yaws as Array).size()
	# Stands with no drop beside them first; a ledge only for what those cannot show.
	var inner: PackedVector3Array = roam._off_ledges(samples)
	for pool: PackedVector3Array in ([inner, samples] if inner.size() < samples.size() else [inner]):
		var got := _greedy(roam, pool, targets, seen, limit - used)
		dropped += int(got.dropped)
		for s: Dictionary in got.stops:
			used += (s.yaws as Array).size()
			stops.append(s)
	# PLAN_STANDS cells are wide on a large map: frames left over go to stands among the samples still unseen, twice.
	for pass_no in 2:
		var rest := PackedVector3Array()
		for i in targets.size():
			if not seen.has(i):
				rest.append(targets[i])
		if targets.size() - rest.size() >= ceili(targets.size() * TARGET):
			break
		var more := _greedy(roam, rest, targets, seen, limit - used)
		dropped += int(more.dropped)
		for s: Dictionary in more.stops:
			used += (s.yaws as Array).size()
			stops.append(s)
	roam._dropped = dropped
	return _walk(stops)


## Adds the best view again and again; views at one stand become one stop. Marks what they show in [param seen].
static func _greedy(roam: Object, pool: PackedVector3Array, targets: PackedVector3Array, seen: Dictionary, frames: int) -> Dictionary:
	var out := {"stops": [] as Array[Dictionary], "dropped": 0}
	var goal := ceili(targets.size() * TARGET)
	if frames <= 0 or seen.size() >= goal:
		return out
	var views: Array[Dictionary] = []
	for at in _stands(pool, float(roam._step)):
		var eye: Vector3 = roam._eye_pos(at)
		var sees := _visible(roam, eye, targets, seen)
		if sees.is_empty():
			continue
		for k in YAWS:
			var yaw := TAU * k / YAWS
			var framed := _framed(roam, eye, yaw, targets, sees)
			if not framed.is_empty():
				views.append({"eye": eye, "yaw": yaw, "sees": framed, "gain": framed.size()})
	var least := maxi(1, targets.size() / 1000)
	var by_eye := {}
	while frames > 0 and seen.size() < goal:
		# A view's gain only ever falls, so one whose recount still beats every other old count is the best.
		var best: Dictionary = {}
		while true:
			best = {}
			for v in views:
				if v.gain >= least and (best.is_empty() or v.gain > best.gain):
					best = v
			if best.is_empty():
				return out
			var gain := 0
			for i: int in best.sees:
				gain += int(not seen.has(i))
			if gain == best.gain:
				break
			best.gain = gain
		best.gain = 0
		if VIEWS.void_view(roam, best.eye, best.yaw):
			out.dropped += 1
			continue
		for i: int in best.sees:
			seen[i] = true
		if not by_eye.has(best.eye):
			by_eye[best.eye] = {"pos": best.eye, "yaws": [] as Array[float], "kind": "walk"}
			out.stops.append(by_eye[best.eye])
		by_eye[best.eye].yaws.append(best.yaw)
		frames -= 1
	return out


static func _thin(samples: PackedVector3Array) -> PackedVector3Array:
	if samples.size() <= PLAN_SAMPLES:
		return samples
	var out := PackedVector3Array()
	for i in PLAN_SAMPLES:
		out.append(samples[int(float(i) * samples.size() / PLAN_SAMPLES)])
	return out


## One sample per cell of [param step] metres, wider cells until there are at most PLAN_STANDS.
static func _stands(pool: PackedVector3Array, step: float) -> Array:
	while true:
		var cells := {}
		for p in pool:
			cells[Vector3i(floori(p.x / step), floori(p.y / minf(step, 4.0)), floori(p.z / step))] = p
		if cells.size() <= PLAN_STANDS or step > 200.0:
			return cells.values()
		step *= 1.2
	return []


## At most [param most] of the spin points, none in sight of another nearby; farthest from those already taken first.
static func _apart(roam: Object, spins: Array[Dictionary], most: int) -> Array[Dictionary]:
	var own: Array[Dictionary] = []
	for s in spins:
		var at: Vector3 = s.pos + Vector3(0, 1, 0)
		if not own.any(func(o: Dictionary) -> bool: return at.distance_to(o.pos + Vector3(0, 1, 0)) < SPIN_APART and roam._clear(at, o.pos + Vector3(0, 1, 0))):
			own.append(s)
	if own.size() <= most:
		return own
	var out: Array[Dictionary] = []
	while out.size() < most:
		var far := 0
		var fd := -1.0
		for i in own.size():
			var d := INF
			for o in out:
				d = minf(d, own[i].pos.distance_squared_to(o.pos))
			if d > fd:
				fd = d
				far = i
		out.append(own.pop_at(far))
	return out


## Indices of the targets in range and in clear sight of [param eye], those in [param skip] left out.
static func _visible(roam: Object, eye: Vector3, targets: PackedVector3Array, skip: Dictionary = {}) -> PackedInt32Array:
	var out := PackedInt32Array()
	var reach: float = roam.VIEW_RANGE * roam.VIEW_RANGE
	for i in targets.size():
		var p := targets[i] + Vector3(0, 1, 0)
		if eye.distance_squared_to(p) <= reach and not skip.has(i) and roam._clear(eye, p):
			out.append(i)
	return out


static func _framed(roam: Object, eye: Vector3, yaw: float, targets: PackedVector3Array, sees: PackedInt32Array) -> PackedInt32Array:
	var cam: Camera3D = roam._cam
	cam.global_transform = Transform3D(Basis.from_euler(Vector3(0, yaw, 0)), eye)
	var out := PackedInt32Array()
	for i in sees:
		if cam.is_position_in_frustum(targets[i] + Vector3(0, 1, 0)):
			out.append(i)
	return out


## Nearest stop next, from the first one, so the clip reads as a walk.
static func _walk(stops: Array[Dictionary]) -> Array[Dictionary]:
	var left := stops.duplicate()
	var shots: Array[Dictionary] = []
	var at: Vector3 = stops[0].pos if not stops.is_empty() else Vector3.ZERO
	var n := 0
	while not left.is_empty():
		var best := 0
		for i in left.size():
			if at.distance_squared_to(left[i].pos) < at.distance_squared_to(left[best].pos):
				best = i
		var s: Dictionary = left.pop_at(best)
		at = s.pos
		var yaws: Array = s.yaws
		yaws.sort()
		for yaw: float in yaws:
			shots.append({"pos": at, "yaw": yaw, "kind": s.kind, "stop": n})
		n += 1
	return shots


## Why the samples no frame showed were missed: "solid" (the point a metre above the floor is inside collision, a nav or collision fault
## of the map), "alone" (open, but nothing around it is in sight: a sealed or cramped pocket), "view" (the plan left it out).
static func unseen(roam: Object, samples: PackedVector3Array, seen: Dictionary) -> Dictionary:
	var out := {"solid": 0, "alone": 0, "view": 0, "at": {}}
	var probe := PhysicsPointQueryParameters3D.new()
	var space: PhysicsDirectSpaceState3D = roam._space
	for i in samples.size():
		if seen.has(i):
			continue
		probe.position = samples[i] + Vector3(0, 1, 0)
		var why := "view"
		if not space.intersect_point(probe, 1).is_empty():
			why = "solid"
		elif not _open(roam, probe.position):
			why = "alone"
		out[why] += 1
		var at: Array = out.at.get_or_add(why, [])
		if at.size() < 5:
			at.append([snappedf(samples[i].x, 0.1), snappedf(samples[i].y, 0.1), snappedf(samples[i].z, 0.1)])
	return out


## Whether at least two of eight level rays from [param p] run 1.5 m clear.
static func _open(roam: Object, p: Vector3) -> bool:
	var clear := 0
	for k in 8:
		clear += int((roam._space as PhysicsDirectSpaceState3D).intersect_ray(PhysicsRayQueryParameters3D.create(p, p + Vector3(cos(TAU * k / 8.0), 0, sin(TAU * k / 8.0)) * 1.5)).is_empty())
	return clear >= 2

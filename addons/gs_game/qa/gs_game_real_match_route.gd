extends RefCounted

## The real-match driver's route (docs/real-match.md): where the player walks next, so a clip shows someone crossing the map and never someone pressed against a wall. Follows the navigation mesh under the player (any NavigationServer3D map the match baked) to a random far point,
## and where no mesh is near picks the most open heading from a ring of chest-height rays. Each step returns how far to turn and whether to walk; [GSGameRealMatch] turns that into look and move actions.
## Preloaded by path, no class_name (a new global class breaks every consumer until it re-imports). Tool-only: no API level.

## How close a nav map must come to the player's feet to be the one they stand on, and how near a waypoint counts as reached (metres, times
## the body scale).
const SNAP := 3.0
const REACH := 1.5
## A route's least length: shorter goals end the walk in a corner of the first room.
const MIN_LEG := 8.0
## Ray ring for the fallback: rays and their length.
const PROBES := 16
const PROBE_LEN := 12.0
## Waypoints older than this many steps are replanned (a route that never ends is usually one that cannot be walked).
const MAX_AGE := 30
## Turns larger than this (degrees) stop the walk until the view faces the waypoint: walking while turning hard grazes the walls.
const STOP_TURN := 60.0
## Ledges: how far ahead of the feet the walk looks for floor, and how far below the feet floor may be and still count (a stair, a
## kerb); more is a drop the walk would fall off (a platform's edge in smash-copter, a roof).
const LEDGE_AHEAD := 1.2
const LEDGE_DROP := 1.5
## How many visited spots are remembered, and how close a goal may come to one before it scores lower.
const MEMORY := 12
const NEAR_VISITED := 6.0
const Camera := preload("gs_game_real_match_camera.gd")

var path: PackedVector3Array = []
var next := 0
## "navmesh", "probe" or "" (no plan yet).
var source := ""
var travelled := 0.0
var replans := 0
var stuck := 0
var _visited: Array[Vector3] = []
var _last_at := Vector3.INF
var _walked := false
var _still := 0
var _back := 0
var _age := 0
var _map := RID()
var _rng := RandomNumberGenerator.new()


func _init(seed_value: int = 0) -> void:
	if seed_value != 0:
		_rng.seed = seed_value
	else:
		_rng.randomize()


## Starts over (a new clip, a respawn).
func reset() -> void:
	path = PackedVector3Array()
	next = 0
	_last_at = Vector3.INF
	_walked = false
	_still = 0
	_back = 0
	_age = 0
	_map = RID()


## One step for [param me] facing [param forward]: {"turn": degrees, positive = turn left, "forward": walk, "back": back off}.
## [param scale] is the body's size next to a person.
func step(me: Node3D, forward: Vector3, scale: float = 1.0) -> Dictionary:
	var at := me.global_position
	var moved := 0.0 if _last_at == Vector3.INF else _flat(at - _last_at).length()
	if moved < 10.0 * scale:
		travelled += moved
	else:
		reset()  # a respawn or teleport: the old route starts somewhere else
	_last_at = at
	if _walked and moved < 0.2 * scale:
		_still += 1
	else:
		_still = 0
	if _back > 0:
		_back -= 1
		_walked = false
		return {"turn": 0.0, "forward": false, "back": true}
	if _still >= 2:
		# Pressed into something: back off a step and plan away from it.
		stuck += 1
		_still = 0
		_back = 1
		_remember(at)
		_plan(me, at, forward, scale, true)
		_walked = false
		return {"turn": 0.0, "forward": false, "back": true}
	next = advance(path, next, at, REACH * scale)
	_age += 1
	if next >= path.size() or _age > MAX_AGE:
		_remember(at)
		_plan(me, at, forward, scale, false)
		next = advance(path, 0, at, REACH * scale)
	if next >= path.size():
		_walked = true
		return {"turn": 0.0, "forward": true, "back": false}
	var turn := turn_angle(forward, path[next] - at)
	_walked = absf(turn) < STOP_TURN
	if _walked and not floor_ahead(me, at, forward, LEDGE_AHEAD * scale, scale):
		# A ledge in front: stop and plan away from it rather than walk off (the ray ring is at chest height and sees no edge; a nav mesh
		# baked over the sea or a kill floor leads off the map too: hide-n-seek's judge saw a clip of falls and respawns).
		_remember(at + _flat(forward).normalized() * LEDGE_AHEAD * scale)
		_plan(me, at, forward, scale, true)
		_walked = false
		return {"turn": 0.0, "forward": false, "back": false}
	return {"turn": turn, "forward": _walked, "back": false}


## Whether there is floor [param ahead] metres from [param at] along [param dir], no further than LEDGE_DROP below the feet.
static func floor_ahead(me: Node3D, at: Vector3, dir: Vector3, ahead: float, scale: float = 1.0) -> bool:
	var f := _flat(dir)
	if f.length_squared() < 1e-6:
		return true
	var p := at + f.normalized() * ahead
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 1.0 * scale, p - Vector3.UP * LEDGE_DROP * scale)
	q.exclude = Camera.body_rids(me)
	return not me.get_world_3d().direct_space_state.intersect_ray(q).is_empty()


# Pure helpers (examples/headless_real_match_route.gd tests them)

## The signed angle in degrees, about +Y, from [param forward] to [param to] on the ground plane: positive turns left (counter-clockwise
## seen from above, the way yaw grows in Godot).
static func turn_angle(forward: Vector3, to: Vector3) -> float:
	var f := _flat(forward)
	var t := _flat(to)
	if f.length_squared() < 1e-6 or t.length_squared() < 1e-6:
		return 0.0
	return rad_to_deg(f.signed_angle_to(t, Vector3.UP))


## The first waypoint of [param route] from [param index] on that is further than [param reach] from [param at] on the ground plane.
static func advance(route: PackedVector3Array, index: int, at: Vector3, reach: float) -> int:
	var i := maxi(index, 0)
	while i < route.size() and _flat(route[i] - at).length() < reach:
		i += 1
	return i


## The ring heading to walk: the most open one, a little biased toward [param ahead] (the current heading's index) so the walk does not
## zig-zag, minus [param penalty] per heading (visited ground). With [param away], headings within 45 degrees of ahead score a third.
static func pick_heading(clear: PackedFloat32Array, ahead: int, penalty: PackedFloat32Array, away: bool = false) -> int:
	var n := clear.size()
	var best := -1
	var best_score := -INF
	for k in n:
		var diff := TAU * float(k - ahead) / float(n)
		var score := clear[k] * (0.75 + 0.25 * cos(diff))
		if away and cos(diff) > 0.7:
			score /= 3.0
		if k < penalty.size():
			score -= penalty[k]
		if score > best_score:
			best_score = score
			best = k
	return best


## The ring heading [param k] of [param n] as a unit vector on the ground: 0 is -Z (Godot's forward), growing counter-clockwise.
static func ring_dir(k: int, n: int) -> Vector3:
	var a := TAU * float(k) / float(n)
	return Vector3(-sin(a), 0.0, -cos(a))


## The ring index nearest [param dir].
static func ring_index(dir: Vector3, n: int) -> int:
	var a := atan2(-dir.x, -dir.z)
	return posmod(roundi(a / TAU * n), n)


## A route's length along its waypoints from [param from].
static func route_length(from: Vector3, route: PackedVector3Array) -> float:
	var total := 0.0
	var prev := from
	for p in route:
		total += prev.distance_to(p)
		prev = p
	return total


static func _flat(v: Vector3) -> Vector3:
	return Vector3(v.x, 0.0, v.z)


# Planning

func _remember(at: Vector3) -> void:
	_visited.append(at)
	if _visited.size() > MEMORY:
		_visited.remove_at(0)


func _near_visited(p: Vector3) -> int:
	var n := 0
	for v in _visited:
		if _flat(v - p).length() < NEAR_VISITED:
			n += 1
	return n


func _plan(me: Node3D, at: Vector3, forward: Vector3, scale: float, away: bool) -> void:
	replans += 1
	_age = 0
	next = 0
	if _plan_nav(at, forward, scale, away):
		source = "navmesh"
		return
	_plan_probe(me, at, forward, scale, away)
	source = "probe"


## The nav map the player stands on: the one whose closest point to the feet is nearest, within SNAP.
func _nav_map(at: Vector3, scale: float) -> RID:
	if _map.is_valid() and NavigationServer3D.map_is_active(_map):
		var q := NavigationServer3D.map_get_closest_point(_map, at)
		if q.distance_to(at) < SNAP * scale:
			return _map
	var best := RID()
	var best_d := SNAP * scale
	for m: RID in NavigationServer3D.get_maps():
		if not NavigationServer3D.map_is_active(m) or NavigationServer3D.map_get_regions(m).is_empty():
			continue
		var d := NavigationServer3D.map_get_closest_point(m, at).distance_to(at)
		if d < best_d:
			best_d = d
			best = m
	_map = best
	return best


func _plan_nav(at: Vector3, forward: Vector3, scale: float, away: bool) -> bool:
	var map := _nav_map(at, scale)
	if not map.is_valid():
		return false
	var start := NavigationServer3D.map_get_closest_point(map, at)
	var best := PackedVector3Array()
	var best_score := -INF
	for _k in 12:
		var goal := NavigationServer3D.map_get_random_point(map, 1, false)
		var route := NavigationServer3D.map_get_path(map, start, goal, true, 1)
		if route.size() < 2 or route[route.size() - 1].distance_to(goal) > REACH * scale:
			continue
		var length := route_length(at, route)
		if length < MIN_LEG * scale:
			continue
		# Far but not across the whole map (a clip is ~9 s of walking), new ground, and when stuck not straight back into the obstacle.
		var score := minf(length, 40.0 * scale) - 15.0 * _near_visited(goal)
		if away and absf(turn_angle(forward, route[1] - at)) < 45.0:
			score -= 10.0
		if score > best_score:
			best_score = score
			best = route
	if best.is_empty():
		return false
	path = best
	return true


func _plan_probe(me: Node3D, at: Vector3, forward: Vector3, scale: float, away: bool) -> void:
	var space := me.get_world_3d().direct_space_state
	var exclude := Camera.body_rids(me)
	var chest := at + Vector3(0.0, 1.0 * scale, 0.0)
	var clear := PackedFloat32Array()
	var penalty := PackedFloat32Array()
	clear.resize(PROBES)
	penalty.resize(PROBES)
	for k in PROBES:
		var dir := ring_dir(k, PROBES)
		var q := PhysicsRayQueryParameters3D.create(chest, chest + dir * PROBE_LEN * scale)
		q.exclude = exclude
		var hit := space.intersect_ray(q)
		clear[k] = PROBE_LEN * scale if hit.is_empty() else chest.distance_to(hit.position as Vector3)
		# A heading is only as open as its floor: the first ledge along it ends it.
		var d := 1.0 * scale
		while d < clear[k]:
			var p := at + dir * d
			var down := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 1.0 * scale, p - Vector3.UP * LEDGE_DROP * scale)
			down.exclude = exclude
			if space.intersect_ray(down).is_empty():
				clear[k] = maxf(0.0, d - 1.0 * scale)
				break
			d += 1.0 * scale
		penalty[k] = 0.0
		for v in _visited:
			var off := _flat(v - at)
			if off.length() > 1.0 and off.length() < NEAR_VISITED * scale and off.normalized().dot(dir) > 0.8:
				penalty[k] += 2.0 * scale
	var k := pick_heading(clear, ring_index(forward, PROBES), penalty, away)
	var dir := ring_dir(k, PROBES)
	var reach := clampf(clear[k] - 1.5 * scale, 1.0 * scale, 8.0 * scale)
	path = PackedVector3Array([at + dir * reach])


## Holds a look action at [param strength] (0 releases it), adding the action when the project has none: the controller reads it if
## present (GSFpsSampler's analogue look) and nothing else binds it.
static func look(action: StringName, strength: float) -> void:
	if not InputMap.has_action(action):
		if strength <= 0.0:
			return
		InputMap.add_action(action)
	if strength > 0.0:
		Input.action_press(action, strength)
	else:
		Input.action_release(action)


## Turns the view by the analogue look actions: left for a positive [param turn], right for a negative one, at [param strength].
static func turn_look(turn: float, strength: float) -> void:
	look(&"gs_fps_look_left", strength if turn > 0.0 else 0.0)
	look(&"gs_fps_look_right", strength if turn < 0.0 else 0.0)

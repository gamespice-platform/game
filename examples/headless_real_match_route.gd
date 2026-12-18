extends Node

## Real-match's route and camera placement (qa/gs_game_real_match_route.gd, gs_game_real_match_camera.gd): the turn sign, waypoint
## advance and heading pick; a driver in a dead-end corridor picks the open way out; a driver on a nav mesh plans a route on it; the spring
## arm stops short of a wall; a camera spot inside another body's drawn box is refused for a clear one.

const Route := preload("res://addons/gs_game/qa/gs_game_real_match_route.gd")
const Placement := preload("res://addons/gs_game/qa/gs_game_real_match_camera.gd")

var _passed := 0
var _failed := 0


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok    %s" % what)
	else:
		_failed += 1
		print("  FAIL  %s" % what)


func _ready() -> void:
	_pure()
	await _corridor()
	await _ledge()
	await _navmesh()
	await _cameras()
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _pure() -> void:
	const RM := preload("res://addons/gs_game/qa/gs_game_real_match.gd")
	_check(is_equal_approx(RM.melee_delay(true, 0.12), 0.12), "a melee clip waits the melee wait before the first-person shot")
	_check(RM.melee_delay(false, 0.12) == 0.0, "a gun clip does not wait")
	_check(RM.melee_delay(true, -1.0) == 0.0 and is_equal_approx(RM.melee_delay(true, 5.0), 5.0), "the wait is never negative and has no cap")
	var fwd := Vector3(0, 0, -1)
	_check(is_equal_approx(Route.turn_angle(fwd, Vector3(-1, 0, 0)), 90.0), "a waypoint to the left is +90 (look_left)")
	_check(is_equal_approx(Route.turn_angle(fwd, Vector3(1, 0, 0)), -90.0), "a waypoint to the right is -90 (look_right)")
	_check(absf(Route.turn_angle(fwd, Vector3(0, 5, -3))) < 0.01, "height does not count toward the turn")
	_check(Route.turn_angle(fwd, Vector3.ZERO) == 0.0, "a waypoint underfoot is no turn")
	var path := PackedVector3Array([Vector3(0, 0, -1), Vector3(0, 0, -5), Vector3(0, 0, -10)])
	_check(Route.advance(path, 0, Vector3.ZERO, 1.5) == 1, "a waypoint within reach is passed")
	_check(Route.advance(path, 2, Vector3(0, 0, -9.5), 1.5) == 3, "the last waypoint reached ends the route")
	_check(Route.advance(path, 0, Vector3(0, 0, -9.5), 1.5) == 0, "waypoints are passed in order, none skipped")
	_check(Route.advance(path, 2, Vector3.ZERO, 1.5) == 2, "advance never goes back")
	for k in 16:
		if Route.ring_index(Route.ring_dir(k, 16), 16) != k:
			_check(false, "ring_dir and ring_index agree at %d" % k)
	_check(Route.ring_dir(0, 16).is_equal_approx(fwd) and Route.ring_dir(4, 16).is_equal_approx(Vector3(-1, 0, 0)), "ring 0 is forward, a quarter is left")
	var clear := PackedFloat32Array([1, 1, 1, 1, 12, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
	var none := PackedFloat32Array()
	none.resize(16)
	_check(Route.pick_heading(clear, 0, none) == 4, "the open heading wins over a wall straight ahead")
	clear = PackedFloat32Array([12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12])
	_check(Route.pick_heading(clear, 3, none) == 3, "all open: keep the heading")
	_check(cos(TAU * Route.pick_heading(clear, 3, none, true) / 16.0 - TAU * 3 / 16.0) <= 0.7, "stuck: turn away from the old heading")
	var pen := none.duplicate()
	pen[3] = 20.0
	_check(Route.pick_heading(clear, 3, pen) != 3, "visited ground ahead turns the walk")
	_check(is_equal_approx(Route.route_length(Vector3.ZERO, path), 10.0), "route length sums the legs")
	var boxes: Array[AABB] = [AABB(Vector3(-0.3, 1.4, -0.3), Vector3(0.6, 0.4, 0.6))]
	_check(not Placement.teleported(Vector3.INF, Vector3.ZERO, 8.0), "no previous frame is no teleport")
	_check(Placement.teleported(Vector3(0, 20, 0), Vector3(0, -30, 0), 8.0), "a purely vertical fall is a teleport")
	_check(Placement.teleported(Vector3.ZERO, Vector3(30, 0, 0), 8.0), "a respawn across the map is a teleport")
	_check(not Placement.teleported(Vector3.ZERO, Vector3(0.3, -0.2, 0.4), 8.0), "a walking step is not")
	_check(Placement.occupied(Vector3(0, 1.6, 0), boxes), "a point in a head's box is occupied")
	_check(not Placement.occupied(Vector3(0, 1.6, 2), boxes), "a point beside it is not")
	_check(Placement.segment_hits(Vector3(0, 1.6, 2), Vector3(0, 1.6, -2), boxes), "a sight line through the head is blocked")
	_check(not Placement.segment_hits(Vector3(2, 1.6, 2), Vector3(2, 1.6, -2), boxes), "a sight line past it is clear")


func _box(at: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var b := BoxShape3D.new()
	b.size = size
	shape.shape = b
	body.add_child(shape)
	body.position = at
	add_child(body)
	return body


func _frames(n: int) -> void:
	for _i in n:
		await get_tree().physics_frame


## A corridor running along +X, closed at -X and at both sides: facing the end wall, the driver must head down the open +X way.
func _corridor() -> void:
	var walls: Array[Node] = [
		_box(Vector3(0, 1, -2), Vector3(40, 2, 0.5)),
		_box(Vector3(0, 1, 2), Vector3(40, 2, 0.5)),
		_box(Vector3(-2, 1, 0), Vector3(0.5, 2, 4)),
		_box(Vector3(0, -0.25, 0), Vector3(40, 0.5, 4)),
	]
	var me := Node3D.new()
	add_child(me)
	await _frames(3)
	var r: RefCounted = Route.new(7)
	var s: Dictionary = r.step(me, Vector3(-1, 0, 0))
	_check(r.source == "probe", "no nav mesh: the ray ring plans (%s)" % r.source)
	_check(r.path.size() == 1 and r.path[0].x > 3.0, "the waypoint lies down the open corridor (%s)" % [r.path])
	_check(float(s.turn) > 120.0 or float(s.turn) < -120.0, "facing the dead end, the turn is about-face (%.0f)" % float(s.turn))
	_check(not bool(s.forward), "no walking while turning that far")
	s = r.step(me, Vector3(1, 0, 0))
	_check(bool(s.forward) and absf(float(s.turn)) < 30.0, "facing down the corridor, walk on")
	# Walked but did not move for two steps: stuck, back off and replan.
	r.step(me, Vector3(1, 0, 0))
	s = r.step(me, Vector3(1, 0, 0))
	_check(bool(s.back) and r.stuck == 1, "pressed against something: back off (stuck %d)" % r.stuck)
	me.free()
	for w in walls:
		w.free()


## A 6 x 6 m platform over nothing (smash-copter's decks): no wall anywhere, but the walk must stay on it.
func _ledge() -> void:
	var deck := _box(Vector3(0, -0.25, 0), Vector3(6, 0.5, 6))
	var me := Node3D.new()
	add_child(me)
	await _frames(3)
	_check(Route.floor_ahead(me, Vector3.ZERO, Vector3(0, 0, -1), 1.2), "floor 1.2 m ahead on the deck")
	_check(not Route.floor_ahead(me, Vector3.ZERO, Vector3(0, 0, -1), 4.0), "no floor past the deck's edge")
	var r: RefCounted = Route.new(5)
	r.step(me, Vector3(0, 0, -1))
	_check(r.path.size() == 1 and absf(r.path[0].x) < 3.0 and absf(r.path[0].z) < 3.0, "the waypoint stays on the deck (%s)" % [r.path])
	me.position = Vector3(0, 0, -2.5)
	r.reset()
	r.path = PackedVector3Array([Vector3(0, 0, -9)])
	r.source = "probe"
	var s: Dictionary = r.step(me, Vector3(0, 0, -1))
	_check(not bool(s.forward), "at the edge with a waypoint beyond it, no step off")
	r.reset()
	r.path = PackedVector3Array([Vector3(0, 0, -9)])
	r.source = "navmesh"
	s = r.step(me, Vector3(0, 0, -1))
	_check(not bool(s.forward), "a nav mesh path past the edge does not step off either")
	me.free()
	deck.free()


## A 30 x 30 m nav mesh on its own map: the driver plans a route on it at least MIN_LEG long that ends on the mesh.
func _navmesh() -> void:
	var map := NavigationServer3D.map_create()
	NavigationServer3D.map_set_cell_size(map, 0.25)
	NavigationServer3D.map_set_active(map, true)
	var nm := NavigationMesh.new()
	nm.cell_size = 0.25
	nm.vertices = PackedVector3Array([Vector3(-15, 0, -15), Vector3(15, 0, -15), Vector3(15, 0, 15), Vector3(-15, 0, 15)])
	nm.add_polygon(PackedInt32Array([0, 1, 2, 3]))
	var region := NavigationServer3D.region_create()
	NavigationServer3D.region_set_navigation_mesh(region, nm)
	NavigationServer3D.region_set_map(region, map)
	await _frames(4)
	var me := Node3D.new()
	add_child(me)
	var r: RefCounted = Route.new(11)
	r.step(me, Vector3(0, 0, -1))
	_check(r.source == "navmesh", "on a nav mesh the route follows it (%s)" % r.source)
	var end: Vector3 = r.path[r.path.size() - 1] if r.path.size() > 0 else Vector3.INF
	_check(end != Vector3.INF and absf(end.x) <= 15.01 and absf(end.z) <= 15.01, "the goal is on the mesh (%s)" % end)
	_check(Route.route_length(Vector3.ZERO, r.path) >= Route.MIN_LEG, "the route is at least MIN_LEG long")
	me.position = Vector3(500, 0, 500)
	r.reset()
	r.step(me, Vector3(0, 0, -1))
	_check(r.source == "probe", "far from every mesh the ray ring plans instead (%s)" % r.source)
	me.free()
	NavigationServer3D.free_rid(region)
	NavigationServer3D.free_rid(map)


## A wall 1 m behind the player: the spring arm stops short of it; a drawn box (another player's head) at the first spot sends the camera
## to the second.
func _cameras() -> void:
	var floor_body := _box(Vector3(0, -0.1, 0), Vector3(12, 0.2, 12))
	var wall := _box(Vector3(0, 1, 2.0), Vector3(6, 4, 0.2))
	var me := Node3D.new()
	add_child(me)
	await _frames(3)
	var space := me.get_world_3d().direct_space_state
	var target := Vector3(0, 1.1, 0)
	var at := Placement.arm(space, target, Vector3(0, 1.5, 3.0), [])
	_check(at.z < 2.0 - Placement.RADIUS + 0.01 and at.z > 1.0, "the spring arm stops in front of the wall (z %.2f)" % at.z)
	_check(Placement.arm(space, target, Vector3(3, 1.5, 0), []).is_equal_approx(Vector3(3, 1.5, 0)), "a clear spot is kept whole")
	var spots: Array[Vector3] = [Vector3(0, 1.5, 3.0), Vector3(3, 1.5, 0)]
	var pick: Dictionary = Placement.choose(me, target, spots, 2.5)
	_check(int(pick.index) == 1 and bool(pick.clear), "a spot the wall pulls in too close is passed over (%s)" % pick)
	pick = Placement.choose(me, target, spots, 1.2)
	_check(int(pick.index) == 1, "a whole arm beats one the wall cuts short but long enough (%s)" % pick)
	var cut_only: Array[Vector3] = [Vector3(0, 1.5, 3.0)]
	pick = Placement.choose(me, target, cut_only, 1.2)
	_check(int(pick.index) == 0 and bool(pick.clear), "with no whole arm the cut one is still used (%s)" % pick)
	var tight: Array[Vector3] = [Vector3(0, 1.5, 1.6), Vector3(3, 1.5, 0)]
	pick = Placement.choose(me, target, tight, 1.2)
	_check(int(pick.index) == 1, "a spot pressed against the wall loses to one with room (%s)" % pick)
	_check(Placement.room(space, Vector3(0, 1.5, 1.7), []) < Placement.ROOM and Placement.room(space, Vector3(3, 1.5, 0), []) >= Placement.ROOM, "room: near a wall is tight, in the open is not")
	var want := Vector3(-3, 1.5, 0) + target
	_check(Placement.glide(me, target, Vector3.INF, want, 1.0).is_equal_approx(want), "no last frame: the chosen spot is taken")
	var half: Vector3 = Placement.glide(me, target, Vector3(3, 0.4, 0), want, 1.0)
	_check(half.is_equal_approx(target + Vector3(0.0, 0.95, 0.0)), "a side change glides through the halfway offset (%s)" % half)
	var wide: Dictionary = Placement.widest(me, target, 3.0, 0.4)
	_check(int(wide.index) != 0 and float(wide.length) > 2.9, "the widest heading is not the one into the wall (%s)" % wide)
	# Hysteresis: the previous spot (3 m behind) stays while it is as good as the best; a wall in its way, or a turn past
	# KEEP_ANGLE, sends the camera to a fresh spot.
	var fresh: Array[Vector3] = [Vector3(3, 1.5, 0), Vector3(-3, 1.5, 0)]
	pick = Placement.choose(me, target, fresh, 1.2, Vector3(0, 0.4, -3))
	_check(bool(pick.get("kept", false)), "the previous spot is kept over a fresh best (%s)" % pick)
	pick = Placement.choose(me, target, fresh, 1.2, Vector3(0, 0.4, 3.0))
	_check(not bool(pick.get("kept", false)), "a previous spot the wall pulls in is not kept (%s)" % pick)
	pick = Placement.choose(me, target, [Vector3(3, 1.5, 0)] as Array[Vector3], 1.2, Vector3(-3, 0.4, 0))
	_check(not bool(pick.get("kept", false)), "a previous spot on the far side of a turn is not kept (%s)" % pick)
	# A spot raised once (the opponent at OPPONENT_HIGH, above-behind) is let go of when the low spot is clear again: real-match
	# judges saw the opponent camera stay overhead for half a clip (FC lane B, launcher D5, smg D5, 2026-12-18).
	pick = Placement.choose(me, target, fresh, 1.2, Vector3(0, 2.0, -3))
	_check(not bool(pick.get("kept", false)) and int(pick.index) == 0, "a previous spot raised over the first is not kept (%s)" % pick)
	# The opponent keeps a narrower heading: one kept past it while the player turned ended up beside or behind him (shotgun D4).
	pick = Placement.choose(me, target, fresh, 1.2, Vector3(0, 0.4, -3), 0.9)
	_check(not bool(pick.get("kept", false)), "a narrower keep angle lets go of a spot a quarter turn off (%s)" % pick)
	pick = Placement.choose(me, target, fresh, 1.2, Vector3(2.4, 0.4, -1.8), 0.9)
	_check(bool(pick.get("kept", false)), "and still keeps one inside it (%s)" % pick)
	_check(Placement.heading_angle(Vector3(1, 0, 0), Vector3(0, 5, 1)) > 1.5, "heading_angle looks from above")
	wall.free()
	var head := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(0.6, 0.6, 0.6)
	head.mesh = bm
	head.position = Vector3(0, 1.5, 3.0)
	add_child(head)
	await _frames(2)
	await get_tree().process_frame
	var boxes := Placement.drawn_boxes(me.get_world_3d(), target, Vector3(0, 1.5, 3.0), me)
	if boxes.is_empty() and DisplayServer.get_name() == "headless":
		print("  skip  drawn-box culling (headless renderer culls nothing)")
	else:
		_check(boxes.size() == 1, "the head's box is found at the spot (%d)" % boxes.size())
		pick = Placement.choose(me, target, spots, 1.2)
		_check(int(pick.index) == 1, "a spot inside another body is passed over (%s)" % pick)
	head.free()
	var space_ok := Placement.over_ground(space, Vector3(3, 1.5, 0), [])
	_check(space_ok, "a spot above the floor has ground below")
	_check(not Placement.over_ground(space, Vector3(20, 1.5, 0), []), "a spot past the floor's edge has none")
	var off_edge: Array[Vector3] = [Vector3(20, 1.5, 0), Vector3(3, 1.5, 0)]
	pick = Placement.choose(me, target, off_edge, 1.2)
	_check(int(pick.index) == 1, "a spot hanging past the map's edge is passed over (%s)" % pick)
	floor_body.free()
	me.free()

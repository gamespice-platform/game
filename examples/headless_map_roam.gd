extends Node

## The map roam's walkable set (addons/gs_game/qa/gs_game_map_roam_reach.gd): floor a path from a spawn reaches is kept,
## a roof that only lies next to it is not. The nav is a stand-in (gs-bot is not part of this addon's CI).
## And its camera plan (gs_game_map_roam_cover.gd): many spawns do not use up the frames, and a pocket nothing sees is named.

const Reach := preload("res://addons/gs_game/qa/gs_game_map_roam_reach.gd")
const Cover := preload("res://addons/gs_game/qa/gs_game_map_roam_cover.gd")
const Roam := preload("res://addons/gs_game/qa/gs_game_map_roam.gd")


class FakeNav:
	## Points at this height or above the stairs have no way up to them.
	var roof_y: float = 2.5
	var stairs_x: float = 20.0
	## False: no drop off the roof either.
	var two_way := true

	func closest(at: Vector3) -> Vector3:
		return at

	func path_length(from: Vector3, to: Vector3) -> float:
		if to.y >= roof_y and to.x < stairs_x or not two_way and from.y >= roof_y and from.x < stairs_x:
			return INF
		return from.distance_to(to)

	func island_at(at: Vector3) -> int:
		return 1 if at.y >= roof_y else 0


## A map too large for the path search, which finds nothing; the islands still know.
class LargeNav extends FakeNav:
	func path_length(_from: Vector3, _to: Vector3) -> float:
		return INF

	func joined(from: Vector3, to: Vector3) -> bool:
		return super.path_length(from, to) < INF


## What the camera plan reads of a roam, over this scene's own collision.
class FakeRoam:
	const VIEW_RANGE := 40.0
	var _spin := 8
	var _step := 4.0
	var _max_frames := 150
	var _dropped := 0
	var _cam: Camera3D
	var _space: PhysicsDirectSpaceState3D

	func _eye_pos(at: Vector3) -> Vector3:
		return at + Vector3(0, 1.7, 0)

	func _off_ledges(samples: PackedVector3Array) -> PackedVector3Array:
		return samples

	func _clear(from: Vector3, to: Vector3) -> bool:
		return _space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to)).is_empty()


var _passed := 0
var _failed := 0


func _ready() -> void:
	var cells := {}
	for x in 8:
		cells[Vector3i(x, 0, 0)] = Vector3(x * 1.5 + 0.7, 0.0, 0.7)
	var roof := Vector3(4.6, 3.0, 0.7)
	cells[Vector3i(3, 2, 0)] = roof
	var upstairs := Vector3(30.0, 3.0, 0.7)
	cells[Vector3i(20, 2, 0)] = upstairs
	var spawns: Array[Vector3] = [Vector3(0.7, 0.0, 0.7)]
	var kept: Array = Reach.connected(cells, spawns, FakeNav.new())
	_check(not kept.has(roof), "a roof two cells above the floor, with no path to it, is left out")
	_check(kept.has(upstairs), "an upper floor a path reaches is kept, though no cell links it")
	_check(kept.size() == 9, "every floor cell is kept (%d of 9)" % kept.size())
	kept = Reach.connected(cells, spawns, LargeNav.new())
	_check(kept.size() == 9 and not kept.has(roof), "a nav with islands is asked those, not the path search (%d of 9)" % kept.size())
	var left: Dictionary = Reach.left_out(cells, kept, spawns, FakeNav.new())
	_check(left.floor_samples == 10 and left.reached_pct == 90.0 and left.spawn_groups == 1, "the report says how much floor a spawn leads to (%s)" % left)
	_check(left.cut_off.size() == 1 and left.cut_off[0].samples == 1, "and names what was left out")
	var apart: Array[Vector3] = [spawns[0], roof]
	var shut := FakeNav.new()
	shut.two_way = false
	_check(Reach.left_out(cells, kept, apart, shut).spawn_groups == 2, "two spawns no way joins are two groups")
	var none: Array[Vector3] = []
	kept = Reach.connected(cells, none, FakeNav.new())
	_check(kept.has(cells[Vector3i(0, 0, 0)]) and not kept.has(roof), "with no spawn, the largest island's floor")
	var cache := {}
	var navy: Dictionary = Roam.navy_info(_plain(Color(0.1, 0.15, 0.35)), cache)
	var grey: Dictionary = Roam.navy_info(_plain(Color(0.6, 0.6, 0.6)), cache)
	_check(navy.get("navy", 0.0) > 0.9, "a navy texture with no resource path reads as navy")
	_check(grey.get("navy", 1.0) < 0.01, "a second one does not reuse the first one's answer")
	await _check_cover()
	await _check_under_ground()
	print("headless_map_roam: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


## Twelve closed-off halls in a row, 32 spawns packed into the first: the old plan spun at every spawn (256 frames) and had none left to walk.
func _check_cover() -> void:
	_box(Vector3(120, -0.5, 10), Vector3(260, 1, 40))
	for i in 13:
		_box(Vector3(i * 20.0, 2, 10), Vector3(0.4, 4, 20))
	for z in [0.0, 20.0]:
		_box(Vector3(120, 2, z), Vector3(240, 4, 0.4))
	var roam := FakeRoam.new()
	roam._cam = Camera3D.new()
	add_child(roam._cam)
	for _i in 3:
		await get_tree().physics_frame
	roam._space = get_viewport().world_3d.direct_space_state
	var samples := PackedVector3Array()
	for x in range(1, 240, 2):
		for z in range(1, 20, 2):
			if x % 20 != 0:
				samples.append(Vector3(x, 0, z))
	var spins: Array[Dictionary] = []
	for i in 32:
		spins.append({"pos": Vector3(2 + (i % 8) * 2, 0, 2 + (i / 8) * 4), "kind": "spawn"})
	var shots: Array[Dictionary] = Cover.plan(roam, samples, spins)
	var seen := {}
	for sh in shots:
		roam._cam.global_transform = Transform3D(Basis.from_euler(Vector3(0, sh.yaw, 0)), sh.pos)
		for i in samples.size():
			var p := samples[i] + Vector3(0, 1, 0)
			if roam._cam.is_position_in_frustum(p) and roam._clear(sh.pos, p):
				seen[i] = true
	var share := float(seen.size()) / samples.size()
	_check(share >= Cover.TARGET, "every hall is seen though 32 spawns share the first (%d%%)" % roundi(share * 100.0))
	_check(shots.size() <= 150, "within the frames (%d)" % shots.size())
	_check(shots.filter(func(s: Dictionary) -> bool: return s.kind == "spawn").size() == 8 * _spots(shots, "spawn"), "a spawn is still looked around from")
	_check(_spots(shots, "spawn") < 8, "spawns in sight of each other share a spin (%d of 32)" % _spots(shots, "spawn"))
	_check(Cover.budget(150, 94662) == 450 and Cover.budget(150, 100) == 150, "a large map gets more frames, up to three times")
	var odd := PackedVector3Array([Vector3(20, 0, 10), Vector3(50, 0, 10)])
	var why: Dictionary = Cover.unseen(roam, odd, {})
	_check(why.solid == 1 and why.view == 1, "a sample inside a wall is told from one merely not looked at")


func _spots(shots: Array[Dictionary], kind: String) -> int:
	var at := {}
	for s in shots:
		if s.kind == kind:
			at[s.stop] = true
	return at.size()


## One sheet of ground at y 0, as [GSMapTerrain] builds it, over a slab at -8: open hill, floor under the hill, a basement with its
## own ceiling under the hill, and a slab past the hill's edge under an awning. A one-sided tree card stands over the hill.
func _check_under_ground() -> void:
	var at := Vector3(500, 0, 0)
	_sheet("Terrain", at, 10.0)
	_sheet("Awning", at + Vector3(20, -4, 0), 2.0)
	_sheet("Tree", at + Vector3(-5, 4, 1), 2.0)
	_box(at + Vector3(0, -8.5, 0), Vector3(60, 1, 60))
	_box(at + Vector3(6, -4.0, 6), Vector3(4, 0.5, 4))
	for i in 3:
		await get_tree().physics_frame
	var hill := at + Vector3(-5, 0, 1)
	var under := at + Vector3(-5, -8, 1)
	var cellar := at + Vector3(6, -8, 6)
	var beyond := at + Vector3(20, -8, 0)
	var got: Dictionary = Reach.under_ground([hill, under, cellar, beyond], get_viewport().world_3d.direct_space_state)
	_check(got.has(under), "floor on the underside of one-sided ground is not walkable")
	_check(not got.has(hill), "the ground itself is")
	_check(not got.has(cellar), "a cellar with its own ceiling under it is")
	_check(not got.has(beyond), "so is floor past the ground's edge, under a one-sided awning")
	var plane := MeshInstance3D.new()
	var quad := PlaneMesh.new()
	quad.size = Vector2(4, 4)
	plane.mesh = quad
	add_child(plane)
	plane.global_position = under - Vector3(0, 0.2, 0)
	var bare := under + Vector3(0, 0, 5)
	var drawn: Dictionary = Reach.drawn_floor([under, bare], [plane] as Array[MeshInstance3D])
	_check(drawn.has(under) and not drawn.has(bare), "floor with a surface drawn on it is told from a bare slab")
	plane.visible = false
	_check(Reach.drawn_floor([under], [plane] as Array[MeshInstance3D]).is_empty(), "a hidden mesh draws no floor")
	_check(Reach.spread(got.keys(), 24) == [[495.0, -8.0, 1.0]], "the report names the point (%s)" % [Reach.spread(got.keys(), 24)])


## A one-sided square facing up, [param half] metres each way.
func _sheet(called: String, at: Vector3, half: float) -> void:
	var a := at + Vector3(-half, 0, -half)
	var c := at + Vector3(half, 0, half)
	var faces := ConcavePolygonShape3D.new()
	faces.set_faces(PackedVector3Array([a, Vector3(c.x, at.y, a.z), c, a, c, Vector3(a.x, at.y, c.z)]))
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.name = called
	shape.shape = faces
	body.add_child(shape)
	add_child(body)


func _box(at: Vector3, size: Vector3) -> void:
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.shape = BoxShape3D.new()
	(shape.shape as BoxShape3D).size = size
	body.add_child(shape)
	body.position = at
	add_child(body)


func _plain(colour: Color) -> ImageTexture:
	var img := Image.create(8, 8, false, Image.FORMAT_RGB8)
	img.fill(colour)
	return ImageTexture.create_from_image(img)


func _check(ok: bool, what: String) -> void:
	print("  %s %s" % ["ok  " if ok else "FAIL", what])
	_passed += int(ok)
	_failed += int(not ok)

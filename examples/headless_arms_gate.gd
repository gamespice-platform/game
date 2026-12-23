extends Node

## The arms gate (docs/real-match.md "Arms gate") on a synthetic first-person camera: a held pistol passes; a glove filling the view, one at
## the near plane and a weapon off screen fail naming slot, weapon and value; arms growing each swap (the derringer bug) drift past the limit
## within three swaps while steady arms never do; a skinned glove counts at its posed size; pixel coverage masks flicker.

const ArmsGate := preload("res://addons/gs_game/qa/gs_game_arms_gate.gd")
const RealMatchArms := preload("res://addons/gs_game/qa/gs_game_real_match_arms.gd")

var _passed := 0
var _failed := 0
var _cam: Camera3D
var _hands: Node3D


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok    %s" % what)
	else:
		_failed += 1
		print("  FAIL  %s" % what)


func _ready() -> void:
	_cam = Camera3D.new()
	_cam.fov = 75.0
	_cam.near = 0.05
	add_child(_cam)
	_cam.make_current()
	_hands = Node3D.new()
	_hands.name = "Hands"
	_cam.add_child(_hands)
	await get_tree().process_frame
	_limits()
	_coverage()
	_drift()
	_hollow()
	_lensed()
	_skinned()
	_pixels()
	_wording()
	await _aimed_clip()
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _box(size: Vector3, at: Vector3, parent: Node3D = null) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.position = at
	(parent if parent != null else _hands).add_child(mi)
	return mi


func _clear() -> void:
	for c in _hands.get_children():
		_hands.remove_child(c)
		c.free()
	_hands.scale = Vector3.ONE


func _nodes() -> Array[Node3D]:
	var out: Array[Node3D] = [_hands]
	return out


func _limits() -> void:
	var g := ArmsGate.new()
	_check(is_equal_approx(g.max_coverage, 0.35) and is_equal_approx(g.max_drift, 0.15), "default limits: coverage 35%, drift 15%")
	OS.set_environment("GS_ARMS_MAX_COVERAGE", "0.6")
	_check(is_equal_approx(ArmsGate.new().max_coverage, 0.6), "GS_ARMS_MAX_COVERAGE sets the coverage limit")
	OS.unset_environment("GS_ARMS_MAX_COVERAGE")
	OS.set_environment("GS_ARMS_MAX_DRIFT", "0")
	var off := ArmsGate.new()
	_check(off.verdict({"slot": "2", "weapon": "derringer", "drift": 5.0}).is_empty(), "a limit of 0 is no limit")
	OS.unset_environment("GS_ARMS_MAX_DRIFT")


func _coverage() -> void:
	var g := ArmsGate.new()
	_clear()
	var gun := _box(Vector3(0.05, 0.08, 0.25), Vector3(0.18, -0.15, -0.45))
	var geo := g.geometry(_cam, _nodes())
	_check(float(geo.coverage) > 0.0 and float(geo.coverage) < 0.1, "a held pistol covers a little of the view (%.3f)" % float(geo.coverage))
	_check(float(geo.near) == 0.0 and bool(geo.on_screen), "it is clear of the near plane and on screen")
	var nested: Array[Node3D] = [_hands, gun]
	_check(ArmsGate.meshes(nested).size() == 1, "a mesh reached twice (arms under the view model) counts once")
	_box(Vector3(0.6, 0.5, 0.1), Vector3(0.05, -0.1, -0.3))
	geo = g.geometry(_cam, _nodes())
	_check(float(geo.coverage) > 0.35, "a giant glove in front of the eye covers over 35%% (%.3f)" % float(geo.coverage))
	var s := {"slot": "5", "weapon": "lmg", "coverage": geo.coverage, "near": geo.near, "visible": true}
	_check(g.verdict(s).contains("covers"), "the coverage limit fails it")
	s["coverage"] = 0.45
	_check(g.verdict(s).contains("covers"), "45% fails hip-fire")
	s["ads"] = true
	_check(g.verdict(s).contains("max 35%, aiming"), "45% fails aiming down the sights too")
	_clear()
	_box(Vector3(0.3, 0.3, 0.02), Vector3(0.0, 0.0, -0.06))
	geo = g.geometry(_cam, _nodes())
	_check(float(geo.near) > 0.05 and float(geo.min_depth) < 0.08, "a slab 6 cm from the eye is drawn against the near plane (%.3f)" % float(geo.near))
	_check(g.verdict({"slot": "1", "weapon": "knife", "near": geo.near}).contains("within 0.08 m"), "the near-plane limit fails it")
	_clear()
	var behind := _box(Vector3(0.05, 0.08, 0.25), Vector3(0.0, -0.15, 0.6))
	var held: Array[MeshInstance3D] = [behind]
	_check(not ArmsGate.on_screen(_cam, held), "a weapon behind the eye is not on screen")
	_check(g.verdict({"slot": "3", "weapon": "rifle", "visible": false}).contains("not drawn"), "a held weapon not drawn fails")
	_check(g.verdict({"slot": "3", "weapon": "rifle", "visible": false, "ads": true}).is_empty(), "aiming (a scope hides the gun) does not")
	_check(g.verdict({"slot": "3", "weapon": "rifle", "visible": false, "ads": true, "scoped": false}).contains("not drawn"), "aiming with no scope, it does")
	_check(g.verdict({"slot": "3", "weapon": "carbine", "ads": true, "scoped": false, "hands": 0.0}).contains("no hands"), "aimed with no hands on screen fails")
	_check(g.verdict({"slot": "3", "weapon": "sniper", "ads": true, "scoped": true, "hands": 0.0}).is_empty(), "through a scope that hides the arms passes")
	_check(g.verdict({"slot": "3", "weapon": "rifle", "ads": true, "scoped": false, "hands": 0.04}).is_empty(), "aimed with the hands in view passes")
	_clear()


func _drift() -> void:
	var g := ArmsGate.new()
	_clear()
	_box(Vector3(0.08, 0.06, 0.2), Vector3(0.2, -0.2, -0.4))
	var steady := true
	for swap in 12:
		var dr: Array = g.drift("pistol", ArmsGate.signature(_nodes()))
		steady = steady and g.verdict({"slot": "2", "weapon": "pistol", "drift": dr[0], "drift_key": dr[1]}).is_empty()
	_check(steady, "arms that keep their size across 12 swaps never drift")
	# The derringer bug: the arms scale up a little on each draw until a glove fills the view.
	var caught := -1
	var why := ""
	for swap in 12:
		_hands.scale = Vector3.ONE * pow(1.06, swap)
		var dr: Array = g.drift("derringer", ArmsGate.signature(_nodes()))
		why = g.verdict({"slot": "2", "weapon": "derringer", "drift": dr[0], "drift_key": dr[1]})
		if not why.is_empty():
			caught = swap
			break
	_check(caught > 0 and caught <= 3, "arms growing 6%% a swap fail by the third swap (swap %d)" % caught)
	_check(why.contains("slot 2 derringer") and why.contains("mesh_scale drifted +"), "the drift names slot, weapon and measure: %s" % why)
	_hands.scale = Vector3.ONE * 0.8
	var dr: Array = g.drift("derringer", ArmsGate.signature(_nodes()))
	_check(float(dr[0]) < -0.15, "shrinking drifts too (%.2f)" % float(dr[0]))
	var other: Array = g.drift("lmg", ArmsGate.signature(_nodes()))
	_check(float(other[0]) == 0.0, "each weapon is held to its own first draw")
	_clear()
	_pulled()


# The revolver bug: a view model pulled out of a wall is scaled about the eye (same pixels), and a first draw by a wall made every later
# draw read as +73% growth. The pull it reports (duck-typed world_pull_share) is divided out.
func _pulled() -> void:
	var g := ArmsGate.new()
	var script := GDScript.new()
	script.source_code = "extends Node3D\nvar share := 1.0\nfunc world_pull_share() -> float:\n\treturn share\n"
	script.reload()
	var model := Node3D.new()
	model.set_script(script)
	_hands.add_child(model)
	var animated := Node3D.new()
	model.add_child(animated)
	var gun := _box(Vector3(0.08, 0.06, 0.2), Vector3(0.2, -0.2, -0.4), animated)
	model.set(&"share", 0.58)
	animated.scale = Vector3.ONE * 0.58
	_check(is_equal_approx(ArmsGate.pull_share(gun), 0.58), "a mesh under a pulled view model reads its pull")
	g.drift("revolver", ArmsGate.signature(_nodes()))
	model.set(&"share", 1.0)
	animated.scale = Vector3.ONE
	var dr: Array = g.drift("revolver", ArmsGate.signature(_nodes()))
	_check(absf(float(dr[0])) < 0.01, "first drawn by a wall, then clear of it: no drift (%.2f)" % float(dr[0]))
	animated.scale = Vector3.ONE * 1.3
	dr = g.drift("revolver", ArmsGate.signature(_nodes()))
	_check(float(dr[0]) > 0.25, "real growth on an unpulled model still drifts (%.2f)" % float(dr[0]))
	_clear()


# The scope bug: a gun whose box holds the eye while no triangle of it comes near read as 100% of the view at the near plane.
func _hollow() -> void:
	var g := ArmsGate.new()
	_clear()
	var around := _tris(PackedVector3Array([
		Vector3(-0.3, -0.3, -0.5), Vector3(-0.1, -0.3, -0.5), Vector3(-0.3, -0.1, -0.5),
		Vector3(0.3, 0.3, 0.2), Vector3(0.1, 0.3, 0.2), Vector3(0.3, 0.1, 0.2)]))
	_check(around.get_aabb().has_point(Vector3.ZERO), "the hollow mesh's box holds the eye")
	var geo := g.geometry(_cam, _nodes())
	_check(float(geo.near) == 0.0 and float(geo.min_depth) >= 0.08, "a box holding the eye with no triangle near is clear of the near plane (%.3f, %.3f m)" % [float(geo.near), float(geo.min_depth)])
	_clear()
	# The same box, now with a face 6 cm in front of the eye.
	_tris(PackedVector3Array([
		Vector3(-0.2, -0.2, -0.06), Vector3(0.0, 0.2, -0.06), Vector3(0.2, -0.2, -0.06),
		Vector3(0.3, 0.3, 0.2), Vector3(0.1, 0.3, 0.2), Vector3(0.3, 0.1, 0.2)]))
	geo = g.geometry(_cam, _nodes())
	_check(float(geo.near) > 0.05 and is_equal_approx(float(geo.min_depth), 0.06), "a triangle 6 cm from the eye still fails (%.3f, %.3f m)" % [float(geo.near), float(geo.min_depth)])
	_clear()
	# A face running from behind the eye to beyond it, just under the view: no projection, still measured.
	_tris(PackedVector3Array([Vector3(-0.5, -0.03, 0.2), Vector3(0.0, -0.03, -0.4), Vector3(0.5, -0.03, 0.2)]))
	geo = g.geometry(_cam, _nodes())
	_check(float(geo.near) > 0.05, "a triangle reaching behind the eye is measured too (%.3f)" % float(geo.near))
	_clear()


func _tris(vertices: PackedVector3Array) -> MeshInstance3D:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	_hands.add_child(mi)
	return mi


# The aiming bug: the camera zooms and the view model's lens (X and Y only) follows it to keep the picture the same, which read as -21%.
func _lensed() -> void:
	var g := ArmsGate.new()
	var script := GDScript.new()
	script.source_code = "extends Node3D\nvar hands_fov := 51.0\n"
	script.reload()
	var model := Node3D.new()
	model.set_script(script)
	_cam.add_child(model)
	model.rotation = Vector3(0.1, 0.3, 0.2)
	var gun := _box(Vector3(0.08, 0.06, 0.2), Vector3(0.2, -0.2, -0.4), model)
	gun.rotation = Vector3(0.4, -0.5, 0.0)
	var sk := Skeleton3D.new()
	model.add_child(sk)
	sk.add_bone("forearm")
	sk.add_bone("hand")
	sk.set_bone_parent(1, 0)
	sk.set_bone_rest(1, Transform3D(Basis(), Vector3(0.15, -0.1, -0.2)))
	sk.reset_bone_poses()
	var skinned := MeshInstance3D.new()
	skinned.mesh = BoxMesh.new()
	sk.add_child(skinned)
	skinned.skin = Skin.new()
	skinned.skeleton = NodePath("..")
	var nodes: Array[Node3D] = [model]
	var hip := _cam.fov
	GSViewLens.apply(model, _cam, 51.0)
	var first := ArmsGate.signature(nodes)
	g.drift("carbine", first)
	_cam.fov = 40.0
	GSViewLens.apply(model, _cam, 51.0)
	var aimed := ArmsGate.signature(nodes)
	var dr: Array = g.drift("carbine", aimed)
	_check(absf(float(dr[0])) < 0.01, "a zoomed camera and the lens following it: no drift (%.2f %s)" % [float(dr[0]), dr[1]])
	_check(is_equal_approx(float(aimed.reach), float(first.reach)), "nor in the arm's reach (%.3f, %.3f)" % [float(first.reach), float(aimed.reach)])
	model.scale *= 1.3
	dr = g.drift("carbine", ArmsGate.signature(nodes))
	_check(float(dr[0]) > 0.25, "a lensed model that grows still drifts (%.2f)" % float(dr[0]))
	model.scale = Vector3(1.3, 1.3, 1.0)
	dr = g.drift("carbine", ArmsGate.signature(nodes))
	_check(float(dr[0]) > 0.15, "an X and Y scale that is not this camera's lens is not divided out (%.2f)" % float(dr[0]))
	_cam.fov = hip
	_cam.remove_child(model)
	model.free()


func _skinned() -> void:
	var g := ArmsGate.new()
	_clear()
	var sk := Skeleton3D.new()
	sk.position = Vector3(0.1, -0.12, -0.35)
	_hands.add_child(sk)
	sk.add_bone("forearm")
	sk.add_bone("hand")
	sk.set_bone_parent(1, 0)
	sk.set_bone_rest(1, Transform3D(Basis(), Vector3(0.0, 0.0, -0.25)))
	sk.reset_bone_poses()
	var mi := MeshInstance3D.new()
	mi.mesh = BoxMesh.new()
	sk.add_child(mi)
	mi.skin = Skin.new()
	mi.skeleton = NodePath("..")
	_check(ArmsGate.skeletons(_nodes()).size() == 1, "a skinned glove's skeleton is found")
	var small := float(g.geometry(_cam, _nodes()).coverage)
	var sig := ArmsGate.signature(_nodes())
	_check(small > 0.0 and sig.has("bone_scale"), "a skinned glove is measured by its bones (%.3f)" % small)
	sk.scale = Vector3.ONE * 4.0
	var big := float(g.geometry(_cam, _nodes()).coverage)
	_check(big > small * 3.0, "the glove posed four times larger covers far more (%.3f)" % big)
	_check(is_equal_approx(ArmsGate._ray_capsule(Vector3.ZERO, Vector3(0, 0, -1), Vector3(-1, 0, -2), Vector3(1, 0, -2), 0.1), 1.9),
		"a ray hits a capsule at its surface")
	_check(ArmsGate._ray_capsule(Vector3.ZERO, Vector3(0, 0, -1), Vector3(-1, 1, -2), Vector3(1, 1, -2), 0.1) == INF, "and misses one off its line")
	_clear()


func _pixels() -> void:
	var without := Image.create(320, 180, false, Image.FORMAT_RGB8)
	without.fill(Color(0.2, 0.3, 0.4))
	var with := without.duplicate() as Image
	with.fill_rect(Rect2i(0, 0, 160, 180), Color(0.9, 0.7, 0.5))
	var cov := ArmsGate.pixel_coverage(with, without)
	_check(absf(cov - 0.5) < 0.02, "a layer over the left half covers half the pixels (%.3f)" % cov)
	var again := with.duplicate() as Image
	again.fill_rect(Rect2i(0, 0, 80, 180), Color(0.0, 0.0, 0.0))
	var masked := ArmsGate.pixel_coverage(with, without, again)
	_check(absf(masked - 0.25) < 0.02, "pixels that change on their own are masked out (%.3f)" % masked)
	_check(ArmsGate.pixel_coverage(null, without) == -1.0, "a missing frame is -1, not 0")


func _wording() -> void:
	var g := ArmsGate.new()
	var why := g.verdict({"slot": "5", "weapon": "lmg", "coverage": 0.52, "near": 0.0, "drift": 0.0, "visible": true})
	_check(why == "slot 5 lmg: view model covers 52% of the view (max 35%)", "the message names slot, weapon and value: %s" % why)
	_check(RealMatchArms.SOAK_CLIP == "swap_soak", "the soak clip is swap_soak (what gs_game_arms_gate.py --soak-min counts)")
	var roles := RealMatchArms.actions()
	_check(roles is Dictionary, "the soak's actions resolve from the InputMap (%s)" % ",".join(roles.keys()))


# An `@ads` action clip never set the soak's aim flag: its aimed frames reported ads=false and nothing asked where the hands were.
func _aimed_clip() -> void:
	_clear()
	var script := GDScript.new()
	script.source_code = "extends Node3D\nvar _aim_fraction := 1.0\nfunc is_scoped() -> bool:\n\treturn false\n"
	script.reload()
	var model := Node3D.new()
	model.set_script(script)
	_cam.add_child(model)
	_box(Vector3(0.05, 0.08, 0.25), Vector3(0.0, -0.15, -0.45), model)
	var arms := Node3D.new()
	_cam.add_child(arms)
	var glove := _box(Vector3(0.08, 0.08, 0.2), Vector3(0.1, -0.2, -0.4), arms)
	var capture := FakeCapture.new()
	capture.root = get_tree().root
	capture.model = model
	capture.arms = arms
	var gate := RealMatchArms.new(capture)
	await gate.measure("item", "carbine@ads", 1, self, "play")
	_check(capture.errors == 0, "an aimed action frame with the hands in view passes")
	glove.position = Vector3(0.0, -3.0, -0.4)
	await gate.measure("item", "carbine@ads", 2, self, "play")
	_check(capture.errors == 1, "aimed with the hands off screen fails")
	arms.visible = false
	glove.position = Vector3(0.1, -0.2, -0.4)
	await gate.measure("item", "carbine@ads", 3, self, "play")
	_check(capture.errors == 2, "aimed with the arms hidden fails")
	model.set(&"_aim_fraction", 0.1)
	await gate.measure("item", "carbine@ads", 4, self, "play")
	_check(capture.errors == 2, "at the hip the same frame is not held to it")
	model.queue_free()
	arms.queue_free()


class FakeCapture:
	extends RefCounted
	var root: Window
	var model: Node3D
	var arms: Node3D
	var errors := 0

	func _view_model_nodes() -> Array[Node3D]:
		var out: Array[Node3D] = [model]
		if arms.visible:
			out.append(arms)
		return out

	func _arms_nodes() -> Array[Node3D]:
		var out: Array[Node3D] = [arms]
		return out

	func _draws_weapon() -> bool:
		return true

	func _held_weapon(_me: Node) -> String:
		return "carbine"

	func _weapon_slot(_me: Node) -> String:
		return ""

	func _tag() -> String:
		return "fake"

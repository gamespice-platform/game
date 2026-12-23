extends RefCounted

## The real-match arms gate (docs/real-match.md, "Arms gate"): deterministic measures of the first-person view-model and arms layer on one
## frame (coverage by pixels or a ray grid, near-plane coverage, scale drift from the weapon's first draw, weapon drawn), held to limits
## from the environment (GS_ARMS_*, 0 = no limit) before any judge looks. Preloaded by path, no class_name. Tool-only: no API level.

## Grid of eye rays the geometry measure casts (16:9).
const GRID := Vector2i(64, 36)
## Radius of a bone's capsule in metres at bone scale 1 (a forearm, a finger's span).
const BONE_RADIUS := 0.035
## Size the two pixel frames are compared at, and the per-channel difference that counts a pixel as drawn by the layer.
const PIXEL_GRID := Vector2i(192, 108)
const PIXEL_DIFF := 0.1
## How far a view model's X and Y scale may sit from the camera's own lens factor and still be that lens (a zoom a frame ahead of it).
const LENS_MATCH := 0.02

var max_coverage := 0.35
## The coverage limit aiming down the sights, set apart from the hip's; no looser than it (an action clip's aimed frames were always held to 35%).
var max_coverage_ads := 0.35
## The least share of the view the arms draw in an aimed frame that is not through a scope (0: no limit).
var min_hands_ads := 0.005
var max_near := 0.05
var near_m := 0.08
var max_drift := 0.15
## First settled signature per weapon id: what later draws of that weapon are held to.
var _first: Dictionary = {}
## Each mesh's triangles (three vertices each), read once.
var _faces: Dictionary[Mesh, PackedVector3Array] = {}


func _init() -> void:
	max_coverage = _env("GS_ARMS_MAX_COVERAGE", max_coverage)
	max_coverage_ads = _env("GS_ARMS_MAX_COVERAGE_ADS", max_coverage_ads)
	min_hands_ads = _env("GS_ARMS_MIN_HANDS_ADS", min_hands_ads)
	max_near = _env("GS_ARMS_MAX_NEAR", max_near)
	near_m = _env("GS_ARMS_NEAR_M", near_m)
	max_drift = _env("GS_ARMS_MAX_DRIFT", max_drift)


static func _env(name: String, fallback: float) -> float:
	var v := OS.get_environment(name)
	return v.to_float() if v.is_valid_float() else fallback


## Every visible MeshInstance3D under [param nodes] (themselves included), each once (arms mounted under the view model are both).
static func meshes(nodes: Array[Node3D]) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	var seen := {}
	for n in nodes:
		if n == null or not is_instance_valid(n) or not n.is_visible_in_tree():
			continue
		var stack: Array[Node] = [n]
		while not stack.is_empty():
			var at: Node = stack.pop_back()
			if at is Node3D and not (at as Node3D).visible:
				continue
			if at is MeshInstance3D and (at as MeshInstance3D).mesh != null and not seen.has(at.get_instance_id()):
				seen[at.get_instance_id()] = true
				out.append(at as MeshInstance3D)
			stack.append_array(at.get_children())
	return out


## Every Skeleton3D under [param nodes] that drives a visible skinned mesh.
static func skeletons(nodes: Array[Node3D]) -> Array[Skeleton3D]:
	var out: Array[Skeleton3D] = []
	for mi in meshes(nodes):
		var sk := _skeleton_of(mi)
		if sk != null and not out.has(sk):
			out.append(sk)
	return out


static func _skeleton_of(mi: MeshInstance3D) -> Skeleton3D:
	if mi.skin == null and not (mi.get_parent() is Skeleton3D):
		return null
	var sk := mi.get_node_or_null(mi.skeleton) as Skeleton3D
	return sk


## The geometry measure: {coverage, near, min_depth, on_screen} of [param nodes] seen by [param cam]. Rays from a GRID over the view hit
## each rigid mesh's box (in its own space, so a rotated gun is not its world box) and each skinned figure's bones (capsules from parent to
## child, radius BONE_RADIUS times the bone's world scale). Within near_m a box is not trusted (a gun's box can hold the eye while no part of
## it comes close): there the depth is that of the mesh's triangles ([method _near_depths]). on_screen: some box corner or bone sits in front of the eye inside the view.
func geometry(cam: Camera3D, nodes: Array[Node3D]) -> Dictionary:
	var size := cam.get_viewport().get_visible_rect().size
	var rigid: Array[MeshInstance3D] = []
	var bones: Array[PackedVector3Array] = []  # [a, b, (radius, 0, 0)]
	var on_screen := false
	var eye := cam.global_transform
	for mi in meshes(nodes):
		var sk := _skeleton_of(mi)
		if sk != null:
			continue
		rigid.append(mi)
		if not on_screen:
			var box := mi.get_aabb()
			for c in 8:
				if _seen(cam, eye, size, mi.global_transform * box.get_endpoint(c)):
					on_screen = true
					break
	for sk in skeletons(nodes):
		for b in sk.get_bone_count():
			var parent := sk.get_bone_parent(b)
			if parent < 0:
				continue
			var a := sk.global_transform * sk.get_bone_global_pose(parent).origin
			var tip := sk.global_transform * sk.get_bone_global_pose(b).origin
			var s := (sk.global_transform.basis * sk.get_bone_global_pose(b).basis).get_scale()
			var r := BONE_RADIUS * (absf(s.x) + absf(s.y) + absf(s.z)) / 3.0
			bones.append(PackedVector3Array([a, tip, Vector3(r, 0, 0)]))
			if not on_screen and _seen(cam, eye, size, tip):
				on_screen = true
	var hits := 0
	var near := 0
	var min_depth := INF
	var forward := -eye.basis.z
	# Rigid meshes whose box comes within near_m of the eye's plane, and per ray the nearest triangle of any of them there.
	var close: Array[bool] = []
	for mi in rigid:
		close.append(_box_depth(eye, mi) < near_m)
	var tris := _near_depths(cam, size, rigid, close)
	for gy in GRID.y:
		for gx in GRID.x:
			var px := Vector2((gx + 0.5) * size.x / GRID.x, (gy + 0.5) * size.y / GRID.y)
			var o := cam.project_ray_origin(px)
			var d := cam.project_ray_normal(px)
			var best := INF
			for i in rigid.size():
				var mi := rigid[i]
				var inv := mi.global_transform.affine_inverse()
				var lo := inv * o
				var ld := inv.basis * d
				var hit: Variant = mi.get_aabb().intersects_ray(lo, ld)
				if hit is Vector3:
					var depth := (mi.global_transform * (hit as Vector3) - o).dot(forward)
					if close[i]:
						depth = minf(maxf(depth, near_m), tris[gy * GRID.x + gx])
					best = minf(best, depth)
			for seg in bones:
				var t := _ray_capsule(o, d, seg[0], seg[1], seg[2].x)
				if t < INF:
					best = minf(best, (d * t).dot(forward))
			if best < INF:
				hits += 1
				min_depth = minf(min_depth, best)
				if best < near_m:
					near += 1
	var n := float(GRID.x * GRID.y)
	return {"coverage": hits / n, "near": near / n, "min_depth": min_depth if min_depth < INF else -1.0, "on_screen": on_screen}


## The least depth of a box corner of [param mi] along the eye's forward axis (negative behind the eye).
static func _box_depth(eye: Transform3D, mi: MeshInstance3D) -> float:
	var box := mi.get_aabb()
	var least := INF
	for c in 8:
		least = minf(least, (mi.global_transform * box.get_endpoint(c) - eye.origin).dot(-eye.basis.z))
	return least


## Per GRID ray (row by row), the depth of the nearest triangle closer than near_m among the [param rigid] meshes flagged [param close];
## INF where there is none. Both faces count.
func _near_depths(cam: Camera3D, size: Vector2, rigid: Array[MeshInstance3D], close: Array[bool]) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(GRID.x * GRID.y)
	out.fill(INF)
	var eye := cam.global_transform
	var to_eye := eye.affine_inverse()
	var rays := PackedVector3Array()
	rays.resize(out.size())
	for i in out.size():
		var px := Vector2((i % GRID.x + 0.5) * size.x / GRID.x, (floori(i / float(GRID.x)) + 0.5) * size.y / GRID.y)
		rays[i] = to_eye.basis * cam.project_ray_normal(px)
	var cell := size / Vector2(GRID)
	for m in rigid.size():
		if not close[m]:
			continue
		var mesh := rigid[m].mesh
		if not _faces.has(mesh):
			_faces[mesh] = mesh.get_faces()
		var faces := _faces[mesh]
		var at := to_eye * rigid[m].global_transform
		for t in range(0, faces.size() - 2, 3):
			var a := at * faces[t]
			var b := at * faces[t + 1]
			var c := at * faces[t + 2]
			# The camera looks down -Z: depth is -z.
			var least := -maxf(a.z, maxf(b.z, c.z))
			if least >= near_m or minf(a.z, minf(b.z, c.z)) >= 0.0:
				continue
			# The cells the triangle can cover; all of them when it reaches behind the eye and has no projection.
			var from := Vector2i.ZERO
			var to := GRID - Vector2i.ONE
			if least > 0.001:
				var pa := cam.unproject_position(eye * a)
				var pb := cam.unproject_position(eye * b)
				var pc := cam.unproject_position(eye * c)
				from = Vector2i((pa.min(pb).min(pc) / cell - Vector2(0.5, 0.5)).ceil()).max(from)
				to = Vector2i((pa.max(pb).max(pc) / cell - Vector2(0.5, 0.5)).floor()).min(to)
			for gy in range(from.y, to.y + 1):
				for gx in range(from.x, to.x + 1):
					var i := gy * GRID.x + gx
					var hit: Variant = Geometry3D.ray_intersects_triangle(Vector3.ZERO, rays[i], a, b, c)
					if hit is Vector3 and -(hit as Vector3).z < near_m:
						out[i] = minf(out[i], -(hit as Vector3).z)
	return out


## Whether any of [param list] has a box corner in front of the eye inside the view (the held weapon is drawn).
static func on_screen(cam: Camera3D, list: Array[MeshInstance3D]) -> bool:
	var size := cam.get_viewport().get_visible_rect().size
	var eye := cam.global_transform
	for mi in list:
		var box := mi.get_aabb()
		for c in 8:
			if _seen(cam, eye, size, mi.global_transform * box.get_endpoint(c)):
				return true
	return false


static func _seen(cam: Camera3D, eye: Transform3D, size: Vector2, p: Vector3) -> bool:
	if (p - eye.origin).dot(-eye.basis.z) <= 0.01:
		return false
	return Rect2(Vector2.ZERO, size).has_point(cam.unproject_position(p))


## Distance along the unit ray (o, d) to a capsule a-b of radius r, INF on a miss (the closest approach of the ray to the segment).
static func _ray_capsule(o: Vector3, d: Vector3, a: Vector3, b: Vector3, r: float) -> float:
	var ab := b - a
	var ao := o - a
	var len2 := ab.length_squared()
	var t := 0.0
	var s := 0.0
	if len2 < 1e-10:
		t = maxf(-ao.dot(d), 0.0)
	else:
		# Closest points of the ray and the segment's line, the segment parameter clamped, the ray's re-solved for it.
		var dd := d.dot(ab)
		var denom := len2 - dd * dd
		s = clampf((ab.dot(ao) - dd * d.dot(ao)) / denom, 0.0, 1.0) if denom > 1e-10 else 0.0
		t = maxf((a + ab * s - o).dot(d), 0.0)
		s = clampf((o + d * t - a).dot(ab) / len2, 0.0, 1.0)
	var gap := (o + d * t).distance_to(a + ab * s)
	if gap > r:
		return INF
	return maxf(t - sqrt(r * r - gap * gap), 0.0)


## Share of the view the layer draws over: [param with] against [param without] (layer hidden), scaled to PIXEL_GRID, a pixel counting when
## a channel differs by over PIXEL_DIFF. A pixel that also differs between [param with] and [param again] (the layer shown again) changes
## on its own (a flicker) and never counts. -1 when an image is missing.
static func pixel_coverage(with: Image, without: Image, again: Image = null) -> float:
	if with == null or without == null or with.is_empty() or without.is_empty():
		return -1.0
	var imgs: Array[Image] = [with.duplicate() as Image, without.duplicate() as Image]
	if again != null and not again.is_empty():
		imgs.append(again.duplicate() as Image)
	for img in imgs:
		img.convert(Image.FORMAT_RGB8)
		img.resize(PIXEL_GRID.x, PIXEL_GRID.y, Image.INTERPOLATE_BILINEAR)
	var drawn := 0
	for y in PIXEL_GRID.y:
		for x in PIXEL_GRID.x:
			var p := imgs[0].get_pixel(x, y)
			if _differ(p, imgs[1].get_pixel(x, y)) and (imgs.size() < 3 or not _differ(p, imgs[2].get_pixel(x, y))):
				drawn += 1
	return drawn / float(PIXEL_GRID.x * PIXEL_GRID.y)


static func _differ(p: Color, q: Color) -> bool:
	return absf(p.r - q.r) > PIXEL_DIFF or absf(p.g - q.g) > PIXEL_DIFF or absf(p.b - q.b) > PIXEL_DIFF


## The layer's size: the largest world scale of any mesh, the largest world scale of any bone, and the summed bone length (a figure whose
## bones grow without a scale reads as longer). Each is divided by the world pull of the nearest ancestor that reports one
## ([method pull_share]): a view model pulled out of a wall is scaled about the eye, which keeps every pixel where it was, so it is not drift.
## Nor is the hands' own lens ([method unlens]), which follows a zooming camera for the same reason and is taken out first.
static func signature(nodes: Array[Node3D]) -> Dictionary:
	var mesh_scale := 0.0
	for mi in meshes(nodes):
		var s := (unlens(mi) * mi.global_transform.basis).get_scale() / pull_share(mi)
		mesh_scale = maxf(mesh_scale, (absf(s.x) + absf(s.y) + absf(s.z)) / 3.0)
	var bone_scale := 0.0
	var reach := 0.0
	for sk in skeletons(nodes):
		var share := pull_share(sk)
		var flat := unlens(sk)
		for b in sk.get_bone_count():
			var pose := sk.get_bone_global_pose(b)
			var s := (flat * sk.global_transform.basis * pose.basis).get_scale() / share
			bone_scale = maxf(bone_scale, (absf(s.x) + absf(s.y) + absf(s.z)) / 3.0)
			var parent := sk.get_bone_parent(b)
			if parent >= 0:
				reach += (flat * (sk.global_transform * pose.origin - sk.global_transform * sk.get_bone_global_pose(parent).origin)).length() / share
	var out := {"mesh_scale": mesh_scale}
	if bone_scale > 0.0:
		out["bone_scale"] = bone_scale
		out["reach"] = reach
	return out


## The scale a view model applies about the eye to pull out of the world, from the nearest ancestor of [param n] (itself included) with a
## [code]world_pull_share()[/code] method (duck-typed); 1.0 when none has one or it reports nothing usable.
static func pull_share(n: Node) -> float:
	var at := n
	while at != null:
		if at.has_method(&"world_pull_share"):
			var share := float(at.call(&"world_pull_share"))
			return share if share > 0.001 else 1.0
		at = at.get_parent()
	return 1.0


## The basis that takes the hands' lens back out of [param n]'s world basis: the nearest ancestor (itself included) that hangs under a
## Camera3D with a [code]hands_fov[/code] (duck-typed) and is scaled (k, k, 1) as [GSViewLens] scales it for that camera now. Identity
## with none, and for any other scale: only the lens's own factor is divided out, so growth beside it still shows.
static func unlens(n: Node) -> Basis:
	var at := n
	while at != null:
		var cam := at.get_parent() as Camera3D
		var model := at as Node3D
		if cam != null and model != null and &"hands_fov" in model:
			var k := GSViewLens.lens_scale(cam.fov, float(model.get(&"hands_fov")))
			var s := model.scale
			if not is_equal_approx(s.x, s.y) or absf(s.x / maxf(absf(s.z), 0.001) / k - 1.0) > LENS_MATCH:
				break
			var q := model.global_transform.basis
			return q * Basis.from_scale(Vector3(s.z / s.x, s.z / s.y, 1.0)) * q.inverse()
		at = at.get_parent()
	return Basis.IDENTITY


## Relative drift of [param sig] from the first signature recorded under [param key] (recording it when new): the largest relative change
## of any measure, signed (growth is positive). Returns [drift, measure name].
func drift(key: String, sig: Dictionary) -> Array:
	if not _first.has(key):
		_first[key] = sig
		return [0.0, ""]
	var first: Dictionary = _first[key]
	var worst := 0.0
	var which := ""
	for k: String in first:
		if not sig.has(k):
			continue
		var a := float(first[k])
		var b := float(sig[k])
		var rel := (b - a) / maxf(absf(a), 0.001)
		if absf(rel) > absf(worst):
			worst = rel
			which = k
	return [worst, which]


## Holds one sample to the limits. [param s] carries slot, weapon, coverage (pixel when measured, else geometry), near, drift, drift_key,
## visible (null when not checked), ads, and optionally hands (the arms' own cover) and scoped. Returns "" when clean, else every failure, each naming the slot, the weapon and the value.
func verdict(s: Dictionary) -> String:
	var who := "slot %s %s" % [str(s.get("slot", "?")), str(s.get("weapon", "?"))]
	var why: Array[String] = []
	var cov := float(s.get("coverage", 0.0))
	var ads := bool(s.get("ads", false))
	var cap := max_coverage_ads if ads else max_coverage
	if cap > 0.0 and cov > cap:
		why.append("%s: view model covers %d%% of the view (max %d%%%s)" % [who, roundi(cov * 100.0), roundi(cap * 100.0), ", aiming" if ads else ""])
	var near := float(s.get("near", 0.0))
	if max_near > 0.0 and near > max_near:
		why.append("%s: %d%% of the view is drawn within %.2f m of the eye (max %d%%)" % [who, roundi(near * 100.0), near_m, roundi(max_near * 100.0)])
	var dr := float(s.get("drift", 0.0))
	if max_drift > 0.0 and absf(dr) > max_drift:
		why.append("%s: arms %s drifted %+d%% from its first draw (max %d%%)" % [who, str(s.get("drift_key", "")), roundi(dr * 100.0), roundi(max_drift * 100.0)])
	var vis: Variant = s.get("visible")
	# A scope hides the gun by design; aiming without one does not (a sample that cannot say keeps the old exemption).
	if vis is bool and not bool(vis) and not (ads and bool(s.get("scoped", true))):
		why.append("%s: the held weapon is not drawn" % who)
	var hands := float(s.get("hands", -1.0))
	if ads and not bool(s.get("scoped", false)) and min_hands_ads > 0.0 and hands >= 0.0 and hands < min_hands_ads:
		why.append("%s: no hands on screen aiming (%.3f of the view, least %.3f)" % [who, hands, min_hands_ads])
	return "; ".join(why)

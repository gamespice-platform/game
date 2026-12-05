extends RefCounted

## The first-person view-model checks (docs/visual-qa.md, "Avatar, animation and view-model checks") on one frame: each hand bone near
## the weapon's meshes (or its grip markers), the weapon's screen box under a fraction of the view, its barrel axis and roll within
## range of the camera's, one weapon drawn, no mesh floating off the rest of its weapon or arms. Rows as GSClipMetrics; 0 = off;
## preloaded by path. Coverage, near plane and drift stay in gs_game_arms_gate.gd.

const DEFAULTS := {
	"hand_bones": [],
	"grip_nodes": [],
	"grip_m": 0.08,
	"max_screen": 0.45,
	"max_screen_w": 0.0,
	"max_screen_h": 0.0,
	"forward": "-z",
	"max_aim_deg": 25.0,
	"max_roll_deg": 0.0,
	"max_weapons": 1,
	"float_m": 0.1,
}

const ARMS_GATE := preload("res://addons/gs_game/qa/gs_game_arms_gate.gd")
const AXES := {"x": Vector3.RIGHT, "-x": Vector3.LEFT, "y": Vector3.UP, "-y": Vector3.DOWN, "z": Vector3.BACK, "-z": Vector3.FORWARD}


## The rows for the frame [param cam] sees: [param weapons] are every node that could be a drawn weapon (the held one first: the
## grip, screen and aim rows read it), [param arms] the first-person arms rig (null: no grip row). DEFAULTS under [param limits].
static func inspect(cam: Camera3D, weapons: Array[Node3D], arms: Node3D, limits: Dictionary) -> Array[Dictionary]:
	var lim := DEFAULTS.duplicate()
	lim.merge(limits, true)
	var drawn: Array[Node3D] = []
	for w in weapons:
		if not ARMS_GATE.meshes([w] as Array[Node3D]).is_empty():
			drawn.append(w)
	var held: Node3D = drawn[0] if not drawn.is_empty() else null
	var rows: Array[Dictionary] = []
	rows.append(_count(drawn, lim))
	rows.append(_grip(held, arms, lim))
	rows.append(_screen(cam, held, lim))
	rows.append(_aim(cam, held, lim))
	var roots: Array[Node3D] = drawn.duplicate()
	if arms != null:
		roots.append(arms)
	rows.append(_float(roots, lim))
	return rows


## The fraction of [param cam]'s view (width, height, area) the camera-space box of [param nodes]' meshes covers, clipped to the view.
## A box reaching behind the near plane spans the whole view on that side. [param aspect] 0 reads the camera's viewport.
static func screen_box(cam: Camera3D, nodes: Array[Node3D], aspect := 0.0) -> Vector3:
	if aspect <= 0.0:
		var size := cam.get_viewport().get_visible_rect().size
		aspect = size.x / maxf(size.y, 1.0)
	var half_h := tan(deg_to_rad(cam.fov) * 0.5)
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	var eye := cam.global_transform.affine_inverse()
	for mi in ARMS_GATE.meshes(nodes):
		var box := mi.get_aabb()
		for c in 8:
			var p := eye * (mi.global_transform * box.get_endpoint(c))
			var depth := maxf(-p.z, cam.near)
			var ndc := Vector2(p.x / (depth * half_h * aspect), p.y / (depth * half_h))
			if -p.z < cam.near:
				ndc = Vector2(signf(p.x) * INF if p.x != 0.0 else ndc.x, signf(p.y) * INF if p.y != 0.0 else ndc.y)
			lo = lo.min(ndc)
			hi = hi.max(ndc)
	if lo.x > hi.x:
		return Vector3.ZERO
	lo = lo.clamp(Vector2(-1, -1), Vector2(1, 1))
	hi = hi.clamp(Vector2(-1, -1), Vector2(1, 1))
	var w := (hi.x - lo.x) * 0.5
	var h := (hi.y - lo.y) * 0.5
	return Vector3(w, h, w * h)


## The weapon's barrel axis off the camera's look direction and its roll about it, in degrees: Vector2(aim, roll).
static func aim_deg(cam: Camera3D, weapon: Node3D, forward: String) -> Vector2:
	var local: Vector3 = AXES.get(forward.to_lower(), Vector3.FORWARD)
	var basis := weapon.global_transform.basis.orthonormalized()
	var cam_basis := cam.global_transform.basis.orthonormalized()
	var barrel := basis * local
	var aim := rad_to_deg(barrel.angle_to(-cam_basis.z))
	var up := basis.y if absf(local.y) < 0.5 else basis.z
	var roll := rad_to_deg(atan2(up.dot(cam_basis.x), up.dot(cam_basis.y)))
	return Vector2(aim, absf(roll))


## The gap in metres between two boxes (0 when they touch or overlap).
static func gap(a: AABB, b: AABB) -> float:
	var d := Vector3.ZERO
	for i in 3:
		d[i] = maxf(0.0, maxf(b.position[i] - a.end[i], a.position[i] - b.end[i]))
	return d.length()


## The distance from [param p] to [param mi]'s box, measured in the mesh's own space (a rotated gun is not its world box).
static func to_mesh(p: Vector3, mi: MeshInstance3D) -> float:
	var box := mi.get_aabb()
	var local := mi.global_transform.affine_inverse() * p
	var inside := local.clamp(box.position, box.end)
	return (mi.global_transform * inside).distance_to(p)


static func _row(check: String, ok: bool, value: String, limit: String, note := "") -> Dictionary:
	return {"check": check, "pass": ok, "value": value, "limit": limit, "note": note}


static func _skip(check: String, why: String) -> Dictionary:
	return {"check": check, "pass": true, "skip": true, "value": "-", "limit": "-", "note": why}


static func _count(drawn: Array[Node3D], lim: Dictionary) -> Dictionary:
	var most := int(lim["max_weapons"])
	var names := PackedStringArray()
	for w in drawn:
		names.append(String(w.name))
	var ok := not drawn.is_empty() and (most <= 0 or drawn.size() <= most)
	return _row("vm_weapons", ok, str(drawn.size()), "1..%d" % most if most > 0 else ">= 1", ", ".join(names) if not names.is_empty() else "no weapon drawn")


static func _grip(held: Node3D, arms: Node3D, lim: Dictionary) -> Dictionary:
	var hands: Array = lim["hand_bones"]
	var limit := float(lim["grip_m"])
	if limit <= 0.0 or hands.is_empty() or arms == null or held == null:
		return _skip("vm_grip", "off" if limit <= 0.0 else "no hand_bones, arms or weapon")
	var markers: Array = lim["grip_nodes"]
	var meshes := ARMS_GATE.meshes([held] as Array[Node3D])
	var worst := 0.0
	var notes := PackedStringArray()
	for i in hands.size():
		var at := _bone(arms, str(hands[i]))
		if not at.is_finite():
			notes.append("%s: no bone" % hands[i])
			worst = INF
			continue
		var d := INF
		var marker := held.find_child(str(markers[i]), true, false) as Node3D if i < markers.size() else null
		if marker != null:
			d = marker.global_position.distance_to(at)
		else:
			for mi in meshes:
				d = minf(d, to_mesh(at, mi))
		notes.append("%s %.3f m" % [hands[i], d])
		worst = maxf(worst, d)
	return _row("vm_grip", worst <= limit, "%.3f" % worst, "%.3f" % limit, ", ".join(notes))


static func _bone(arms: Node3D, bone: String) -> Vector3:
	var list: Array[Node] = [arms]
	list.append_array(arms.find_children("*", "Skeleton3D", true, false))
	for n in list:
		var sk := n as Skeleton3D
		var i := sk.find_bone(bone) if sk != null else -1
		if i >= 0:
			return sk.global_transform * sk.get_bone_global_pose(i).origin
	return Vector3(INF, INF, INF)


static func _screen(cam: Camera3D, held: Node3D, lim: Dictionary) -> Dictionary:
	var area := float(lim["max_screen"])
	var most_w := float(lim["max_screen_w"])
	var most_h := float(lim["max_screen_h"])
	if cam == null or held == null or (area <= 0.0 and most_w <= 0.0 and most_h <= 0.0):
		return _skip("vm_screen", "no camera or weapon" if cam == null or held == null else "off")
	var box := screen_box(cam, [held] as Array[Node3D])
	var ok := (area <= 0.0 or box.z <= area) and (most_w <= 0.0 or box.x <= most_w) and (most_h <= 0.0 or box.y <= most_h)
	return _row("vm_screen", ok, "%.3f" % box.z, "%.3f" % area, "box %.0f%% wide, %.0f%% high (limits %.2f, %.2f; 0 = off)" % [box.x * 100.0, box.y * 100.0, most_w, most_h])


static func _aim(cam: Camera3D, held: Node3D, lim: Dictionary) -> Dictionary:
	var most := float(lim["max_aim_deg"])
	var roll_most := float(lim["max_roll_deg"])
	if cam == null or held == null or (most <= 0.0 and roll_most <= 0.0):
		return _skip("vm_aim", "no camera or weapon" if cam == null or held == null else "off")
	var a := aim_deg(cam, held, str(lim["forward"]))
	var ok := (most <= 0.0 or a.x <= most) and (roll_most <= 0.0 or a.y <= roll_most)
	return _row("vm_aim", ok, "%.1f" % a.x, "%.1f" % most, "barrel %s off the view %.1f deg, roll %.1f deg (limit %.1f; 0 = off)" % [lim["forward"], a.x, a.y, roll_most])


# Per root, each mesh's world box against the merged boxes of the root's other meshes: a gap over float_m floats.
static func _float(roots: Array[Node3D], lim: Dictionary) -> Dictionary:
	var limit := float(lim["float_m"])
	if limit <= 0.0:
		return _skip("vm_float", "off")
	var worst := 0.0
	var who := "none"
	for r in roots:
		var list := ARMS_GATE.meshes([r] as Array[Node3D])
		if list.size() < 2:
			continue
		for i in list.size():
			var rest := AABB()
			var first := true
			for j in list.size():
				if j != i:
					var b := list[j].global_transform * list[j].get_aabb()
					rest = b if first else rest.merge(b)
					first = false
			var g := gap(list[i].global_transform * list[i].get_aabb(), rest)
			if g > worst:
				worst = g
				who = "%s/%s" % [r.name, list[i].name]
	return _row("vm_float", worst <= limit, "%.3f" % worst, "%.3f" % limit, "farthest: " + who)

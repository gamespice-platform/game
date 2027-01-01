extends RefCounted

## Ray picking for the world-doc editor ([code]gs_game_map_edit_world.gd[/code]): which item of a GameSpice Spawn world doc is under a ray. Points (spawns, control points, entities) are hit within [param radius] of the ray; a volume by its box. The nearest hit along the ray wins. Static and allocation-light; called on a click, never per frame.

## How high above its foot a spawn or control point is aimed at (the middle of the marker post).
const POINT_LIFT := 0.9
const Phys := preload("../core/gs_game_map_phys.gd")


## The distance from [param p] to the ray (from, unit dir); a point behind the origin measures to the origin.
# hot-script: rules for the workbench and map editor, on a user action. Per-tick work here: WRITE IT IN RUST.
static func ray_distance(from: Vector3, dir: Vector3, p: Vector3) -> float:
	var t := maxf((p - from).dot(dir), 0.0)
	return p.distance_to(from + dir * t)


## Where the ray enters [param box] (0 when it starts inside), or -1 when it misses.
# hot-script: rules for the workbench and map editor, on a user action. Per-tick work here: WRITE IT IN RUST.
static func ray_box(from: Vector3, dir: Vector3, box: AABB) -> float:
	var t_min := 0.0
	var t_max := INF
	for axis in 3:
		var lo := box.position[axis]
		var hi := lo + box.size[axis]
		if absf(dir[axis]) < 0.000001:
			if from[axis] < lo or from[axis] > hi:
				return -1.0
			continue
		var a := (lo - from[axis]) / dir[axis]
		var b := (hi - from[axis]) / dir[axis]
		t_min = maxf(t_min, minf(a, b))
		t_max = minf(t_max, maxf(a, b))
		if t_min > t_max:
			return -1.0
	return t_min


## The item of [param doc] (a GSSpawnWorldDoc; [param doc_script] its script, for the static helpers) under the ray in [param lists]: `{list, key}`, or {} when nothing is within [param radius].
# hot-script: rules for the workbench and map editor, on a user action. Per-tick work here: WRITE IT IN RUST.
static func pick(doc: Object, doc_script: Script, lists: PackedStringArray, from: Vector3, dir: Vector3, radius: float) -> Dictionary:
	var unit := dir.normalized()
	var best := {}
	var best_t := INF
	for list in lists:
		for key: String in doc.call(&"keys", list):
			var it: Dictionary = doc.call(&"item", list, key)
			var t := -1.0
			if list == "volumes":
				var box: AABB = doc_script.call(&"bounds_of", it)
				if box.size == Vector3.ZERO:
					continue
				t = ray_box(from, unit, box)
				# a volume the camera stands in ranks behind every point it holds
				if t == 0.0:
					t = box.size.length()
			elif list == "props":
				var box := Phys.bounds_of(Phys.row_of(it))
				if not box.has_volume():
					continue
				t = ray_box(from, unit, box)
				if t == 0.0:
					t = box.size.length()
			else:
				var p: Vector3 = doc_script.call(&"position_of", list, it)
				if list != "entities":
					p += Vector3.UP * POINT_LIFT
				if ray_distance(from, unit, p) > radius:
					continue
				t = maxf((p - from).dot(unit), 0.0)
			if t >= 0.0 and t < best_t:
				best_t = t
				best = {"list": list, "key": key}
	return best

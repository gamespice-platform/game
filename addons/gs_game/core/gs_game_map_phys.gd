extends RefCounted

## A map prop's physics as the editor sets it and as a game's phys_props rows carry it: the checks, the inspector's
## rows, and the rows a game spawns once an edit layer changed them. Nothing here runs per tick.

const KINDS := ["barrel", "crate", "furniture", "debris", "generic"]
const MATERIALS := ["metal", "wood", "plastic", "glass", "stone", "other"]
const EXPLODE := {"damage": 150.0, "radius": 6.0, "force": 12.0}
const DEFAULT := {"kind": "generic", "mass": 20.0, "health": 0.0, "material": "other"}
const KEYS := ["phys_on", "phys_kind", "phys_material", "phys_mass", "phys_health", "phys_explode", "phys_damage", "phys_radius", "phys_force"]
## A game's map node joins this group and takes map_phys_changed(map_id, authority).
const HOOK_GROUP := &"gs_map_phys"
const MAP_PROPS := "map_props"
const PROPS := "props"
## Two places closer than this are the same prop, in metres.
const SAME_PLACE := 0.05
## What a prop set to explode gets when it had no health, or nothing could set it off.
const EXPLOSIVE_HEALTH := 25.0
const LEAST_MASS := 0.2
const COPIED := ["model", "at", "yaw", "scale", "size", "skin", "stretch", "stand_in"]


## Why this is not a phys object, or "" when it is one.
# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
static func why_bad(phys: Variant) -> String:
	if not phys is Dictionary:
		return "is not an object"
	var it: Dictionary = phys
	if not KINDS.has(it.get("kind")):
		return "has no kind of %s" % ", ".join(KINDS)
	if not MATERIALS.has(it.get("material")):
		return "has no material of %s" % ", ".join(MATERIALS)
	if not _number(it.get("mass"), 0.001):
		return "needs a mass above 0"
	if not _number(it.get("health"), 0.0):
		return "needs a health of 0 or more"
	if not it.has("explode"):
		return ""
	if not it["explode"] is Dictionary:
		return "has an explode that is not an object"
	for key: String in EXPLODE:
		if not _number((it["explode"] as Dictionary).get(key), 0.0):
			return "needs an explosion %s of 0 or more" % key
	return ""


# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
static func _number(value: Variant, least: float) -> bool:
	return (value is float or value is int) and is_finite(float(value)) and float(value) >= least


static func has_key(key: String) -> bool:
	return KEYS.has(key)


## The phys object after one inspector edit; null when the prop is static.
static func edited(phys: Variant, key: String, value: Variant) -> Variant:
	if key == "phys_on":
		return (phys if phys is Dictionary else DEFAULT.duplicate()) if bool(value) else null
	var out: Dictionary = (phys as Dictionary).duplicate(true) if phys is Dictionary else DEFAULT.duplicate()
	match key:
		"phys_kind":
			out["kind"] = str(value)
			if out["kind"] == "barrel":
				out["material"] = "metal"
		"phys_material":
			out["material"] = str(value)
		"phys_mass":
			out["mass"] = maxf(float(value), LEAST_MASS)
		"phys_health":
			out["health"] = maxf(float(value), 0.0)
		"phys_explode":
			if not bool(value):
				out.erase("explode")
			else:
				out["explode"] = EXPLODE.duplicate()
				if float(out.get("health", 0.0)) <= 0.0:
					out["health"] = EXPLOSIVE_HEALTH
		"phys_damage", "phys_radius", "phys_force":
			if out.get("explode") is Dictionary:
				out["explode"][key.trim_prefix("phys_")] = maxf(float(value), 0.0)
	return out


## The inspector's rows for a prop; [param can] is false for one with no model a body could carry.
static func property_rows(phys: Variant, can: bool) -> Array[Dictionary]:
	if not can:
		return [{"key": "phys_none", "label": "Physics", "type": "info", "value": "no model that can move"}]
	var out: Array[Dictionary] = [{"key": "phys_on", "label": "Physics", "type": "bool", "value": phys is Dictionary}]
	if not phys is Dictionary:
		return out
	var it: Dictionary = phys
	out.append({"key": "phys_kind", "label": "Kind", "type": "choice", "value": str(it.get("kind")), "options": _options(KINDS)})
	out.append({"key": "phys_material", "label": "Material", "type": "choice", "value": str(it.get("material")), "options": _options(MATERIALS)})
	out.append({"key": "phys_mass", "label": "Mass (kg)", "type": "number", "value": float(it.get("mass", 0.0)), "step": 1.0, "min": LEAST_MASS})
	out.append({"key": "phys_health", "label": "Health (0 = unbreakable)", "type": "number", "value": float(it.get("health", 0.0)), "step": 5.0, "min": 0.0})
	out.append({"key": "phys_explode", "label": "Explodes", "type": "bool", "value": it.get("explode") is Dictionary})
	if it.get("explode") is Dictionary:
		var bang: Dictionary = it["explode"]
		out.append({"key": "phys_damage", "label": "Damage", "type": "number", "value": float(bang.get("damage", 0.0)), "step": 10.0, "min": 0.0})
		out.append({"key": "phys_radius", "label": "Radius (m)", "type": "number", "value": float(bang.get("radius", 0.0)), "step": 0.5, "min": 0.0})
		out.append({"key": "phys_force", "label": "Force", "type": "number", "value": float(bang.get("force", 0.0)), "step": 1.0, "min": 0.0})
	return out


static func _options(names: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for name: String in names:
		out.append({"value": name, "label": name.capitalize()})
	return out


## One line for the status bar.
static func describe(phys: Variant) -> String:
	if not phys is Dictionary:
		return "static"
	var health := float(phys.get("health", 0.0))
	return "physics, %s, %.1f kg, %s%s" % [phys.get("kind"), float(phys.get("mass", 0.0)),
		"%d health" % int(health) if health > 0.0 else "unbreakable", ", explodes" if phys.get("explode") is Dictionary else ""]


## Whether two records are the same prop of a map.
static func same_prop(a: Dictionary, b: Dictionary) -> bool:
	return str(a.get("model", "")) == str(b.get("model", "")) and _vec(a.get("at")).distance_to(_vec(b.get("at"))) <= SAME_PLACE


## Whether two phys values say the same; anything but an object is static.
# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
static func same_phys(a: Variant, b: Variant) -> bool:
	if not a is Dictionary or not b is Dictionary:
		return (a is Dictionary) == (b is Dictionary)
	return JSON.parse_string(JSON.stringify(a)) == JSON.parse_string(JSON.stringify(b))


## The layer's id for the world's prop at [param index].
# hot-script: menu map editor layer: once per edit or per item while it loads, never per tick
static func item_id(index: int) -> String:
	return "prop-%d" % index


## What a game needs to spawn this record of a world's props list, without its physics: servers often have no world json.
static func row_of(rec: Dictionary) -> Dictionary:
	var out := {}
	for key: String in COPIED:
		if rec.has(key):
			out[key] = rec[key]
	var yaw := float(rec.get("yaw", 0.0))
	var tilt: Variant = rec.get("tilt")
	if tilt is Array and (tilt as Array).size() == 2 and (float(tilt[0]) != 0.0 or float(tilt[1]) != 0.0):
		out["angles"] = [float(tilt[0]), yaw, float(tilt[1])]
	var box := _box_of(rec, yaw)
	if not box.is_empty():
		out["box"] = box
	return out


static func _box_of(rec: Dictionary, yaw: float) -> Dictionary:
	var given: Variant = rec.get("collide")
	if not given is Dictionary:
		given = rec.get("bounds")
	if given is Dictionary and _is_vec(given.get("box")) and _is_vec(given.get("at")):
		return {"size": given["box"], "centre": given["at"], "yaw": float(given.get("yaw", yaw))}
	var size: Variant = rec.get("size")
	if not (size is float or size is int) or float(size) <= 0.0 or not _is_vec(rec.get("at")):
		return {}
	var side := float(size) * float(rec.get("scale", 1.0))
	var at: Array = rec["at"]
	return {"size": [side, side, side], "centre": [at[0], float(at[1]) + side * 0.5, at[2]], "yaw": yaw}


# hot-script: rules runs on a request, a roster change or a map load. Per-tick work here: WRITE IT IN RUST.
static func _is_vec(value: Variant) -> bool:
	return value is Array and (value as Array).size() == 3


# hot-script: rules runs on a request, a roster change or a map load. Per-tick work here: WRITE IT IN RUST.
static func _vec(value: Variant) -> Vector3:
	return Vector3(float(value[0]), float(value[1]), float(value[2])) if _is_vec(value) else Vector3.ZERO


## A world-aligned box around a row_of() record, or an empty one.
# hot-script: rules runs on a request, a roster change or a map load. Per-tick work here: WRITE IT IN RUST.
static func bounds_of(row: Dictionary) -> AABB:
	var box: Dictionary = row.get("box", {})
	if box.is_empty():
		return AABB()
	var size := _vec(box["size"])
	var half := Vector3(1.0, 0.0, 1.0) * Vector2(size.x, size.z).length() * 0.5 + Vector3.UP * size.y * 0.5
	return AABB(_vec(box["centre"]) - half, half * 2.0)


## The rows a game spawns: [param base] (its document's phys_props) with [param layer]'s edits of the map's own props
## and its placed physics props. [param solids] is the document's static collision as [x, y, z, sx, sy, sz, yaw] rows,
## which "drop" indexes; [param box_of] gives a placed prop's box at scale one from its name.
## Returns [param base] itself when nothing touched it. Both ends compute the same rows, in the same order.
static func rows(base: Array, layer: RefCounted, box_of: Callable, solids: Array) -> Array:
	if layer == null:
		return base
	var edits: Dictionary = layer.call(&"table", MAP_PROPS)
	var placed: Dictionary = layer.call(&"table", PROPS)
	var out: Array = []
	var seen := {}
	var used := {}
	var touched := false
	for row: Dictionary in base:
		var id := item_id(int(row.get("prop", -1)))
		if not _is_edit_of(edits.get(id), row):
			out.append(row)
		else:
			seen[id] = true
			touched = true
			if not edits[id]["phys"] is Dictionary:
				continue
			var changed := row.duplicate()
			changed["phys"] = edits[id]["phys"]
			out.append(changed)
		for at: Variant in row.get("drop", []):
			used[int(at)] = true
	for id: String in _in_order(edits):
		if seen.has(id) or not edits[id]["phys"] is Dictionary:
			continue
		out.append(_new_row(edits[id], solids, used))
		touched = true
	for id: String in _in_order(placed):
		if not placed[id].get("phys") is Dictionary:
			continue
		var row := _placed_row(id, placed[id], box_of)
		if not row.is_empty():
			out.append(row)
			touched = true
	return out if touched else base


static func _in_order(items: Dictionary) -> Array:
	var ids := items.keys()
	ids.sort_custom(func(a: String, b: String) -> bool: return a.naturalnocasecmp_to(b) < 0)
	return ids


static func _is_edit_of(edit: Variant, row: Dictionary) -> bool:
	return edit is Dictionary and edit["model"] == row.get("model") and _vec(edit["at"]).distance_to(_vec(row.get("at"))) <= SAME_PLACE


static func _new_row(edit: Dictionary, solids: Array, used: Dictionary) -> Dictionary:
	var row: Dictionary = (edit.get("row", {}) as Dictionary).duplicate(true)
	var box: Dictionary = row.get("box", {})
	row.erase("box")
	row["model"] = edit["model"]
	row["at"] = edit["at"]
	row["prop"] = int(edit["index"])
	row["phys"] = edit["phys"]
	row["drop"] = _drops(box, solids, used)
	if not box.is_empty():
		row["size"] = box["size"]
		row["middle"] = box["centre"]
	return row


## The static boxes that are this prop's own collision: the converter's phys_drops rule, so no wall stays behind.
static func _drops(box: Dictionary, solids: Array, used: Dictionary) -> Array:
	var out: Array = []
	if box.is_empty():
		return out
	var size := _vec(box["size"])
	var near := bounds_of({"box": box}).grow(0.1)
	for n: int in solids.size():
		var it: Array = solids[n]
		if used.has(n) or it.size() < 6 or not near.has_point(Vector3(it[0], it[1], it[2])):
			continue
		if float(it[3]) <= size.x + 0.3 and float(it[4]) <= size.y + 0.3 and float(it[5]) <= size.z + 0.3:
			used[n] = true
			out.append(n)
	return out


## A placed prop as a row: its rotation as the row's Source angles, its box around the turned model.
static func _placed_row(id: String, item: Dictionary, box_of: Callable) -> Dictionary:
	if not box_of.is_valid():
		return {}
	var box: AABB = box_of.call(str(item["prop"]))
	if not box.has_volume():
		return {}
	var turn := _vec(item.get("rot")) * (PI / 180.0)
	var scale := _vec(item.get("scale", [1.0, 1.0, 1.0]))
	var basis := Basis.from_euler(turn)
	var source := basis.get_euler(EULER_ORDER_YZX) * (180.0 / PI)
	var size := box.size * scale.abs()
	var middle := _vec(item["pos"]) + basis * (box.get_center() * scale)
	return {"model": str(item["prop"]), "at": item["pos"], "yaw": source.y, "angles": [-source.z, source.y, source.x],
		"size": [size.x, size.y, size.z], "middle": [middle.x, middle.y, middle.z], "stand_in": "", "drop": [], "prop": -1,
		"phys": item["phys"], "layer": id}

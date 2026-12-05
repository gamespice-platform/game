extends RefCounted

## The avatar checks (docs/visual-qa.md, "Avatar, animation and view-model checks"): visible meshes, a material on every surface, no
## untextured placeholder material, each named part present with depth (not a flat disc) and textured, height and scale against the
## expected values. Rows match GSClipMetrics ({check, pass, value, limit, note}); every limit 0 = off. Preloaded by path, no class_name.

const DEFAULTS := {
	"min_meshes": 1,
	"height_m": 0.0,
	"height_tolerance": 0.1,
	"scale": 1.0,
	"scale_tolerance": 0.05,
	"parts": [],
	"min_part_depth": 0.15,
	"flat_ok": [],
	# Not "*default*": exporters name real, textured materials that ("02___Default"); an untextured one fails as flat anyway.
	"placeholder_names": ["*placeholder*", "*missing*", "*dummy*"],
}

const ARMS_GATE := preload("res://addons/gs_game/qa/gs_game_arms_gate.gd")


## The rows for [param avatar] (any Node3D whose meshes are the avatar) held to DEFAULTS under [param expect].
static func inspect(avatar: Node3D, expect: Dictionary) -> Array[Dictionary]:
	var lim := DEFAULTS.duplicate()
	lim.merge(expect, true)
	var list := ARMS_GATE.meshes([avatar] as Array[Node3D])
	var rows: Array[Dictionary] = []
	rows.append(_meshes(list, lim))
	rows.append(_materials(list))
	rows.append(_placeholders(list, lim))
	rows.append(_parts(list, lim))
	rows.append(_height(list, lim))
	rows.append(_scale(avatar, lim))
	return rows


## The material a surface draws with: the override, the surface override, then the mesh's own; null when it has none (drawn grey).
static func material_of(mi: MeshInstance3D, surface: int) -> Material:
	if mi.material_override != null:
		return mi.material_override
	var own := mi.get_surface_override_material(surface)
	return own if own != null else mi.mesh.surface_get_material(surface)


## Whether [param mat] draws no texture: a BaseMaterial3D without an albedo texture, or a ShaderMaterial whose sampler uniforms are
## all unset. A shader without samplers counts as textured (it paints procedurally on purpose).
static func untextured(mat: Material) -> bool:
	if mat is BaseMaterial3D:
		var tex := (mat as BaseMaterial3D).albedo_texture
		return tex == null or tex.get_width() == 0
	if mat is ShaderMaterial and (mat as ShaderMaterial).shader != null:
		var samplers := 0
		for u: Dictionary in (mat as ShaderMaterial).shader.get_shader_uniform_list():
			if int(u.get("type", 0)) == TYPE_OBJECT:
				samplers += 1
				if (mat as ShaderMaterial).get_shader_parameter(u["name"]) != null:
					return false
		return samplers > 0
	return false


## Whether [param mi]'s [param mat] is a placeholder: named like one, or untextured and not listed in flat_ok (matched against the
## material's name, the mesh node's name and its path).
static func placeholder(mi: MeshInstance3D, mat: Material, lim: Dictionary) -> bool:
	var names := PackedStringArray([mat.resource_name, String(mi.name), str(mi.get_path())])
	for pattern: Variant in lim["flat_ok"]:
		for n in names:
			if n.matchn(str(pattern)):
				return false
	for pattern: Variant in lim["placeholder_names"]:
		if mat.resource_name != "" and mat.resource_name.matchn(str(pattern)):
			return true
	return untextured(mat)


## [param mi]'s box in world space (the rest-pose box of a skinned mesh).
static func world_box(mi: MeshInstance3D) -> AABB:
	return mi.global_transform * mi.get_aabb()


static func _row(check: String, ok: bool, value: String, limit: String, note := "") -> Dictionary:
	return {"check": check, "pass": ok, "value": value, "limit": limit, "note": note}


static func _skip(check: String, why: String) -> Dictionary:
	return {"check": check, "pass": true, "skip": true, "value": "-", "limit": "-", "note": why}


static func _meshes(list: Array[MeshInstance3D], lim: Dictionary) -> Dictionary:
	var want := int(lim["min_meshes"])
	var empty := PackedStringArray()
	for mi in list:
		if mi.mesh.get_surface_count() == 0:
			empty.append(String(mi.name))
	var drawn := list.size() - empty.size()
	var note := "empty: " + ", ".join(empty) if not empty.is_empty() else "visible meshes with surfaces"
	return _row("avatar_meshes", drawn >= want and empty.is_empty(), str(drawn), ">= %d" % want, note)


static func _materials(list: Array[MeshInstance3D]) -> Dictionary:
	var bare := PackedStringArray()
	for mi in list:
		for s in mi.mesh.get_surface_count():
			if material_of(mi, s) == null:
				bare.append("%s#%d" % [mi.name, s])
	return _row("avatar_materials", bare.is_empty(), str(bare.size()), "0", "no material: " + ", ".join(bare) if not bare.is_empty() else "every surface has one")


static func _placeholders(list: Array[MeshInstance3D], lim: Dictionary) -> Dictionary:
	var flat := PackedStringArray()
	for mi in list:
		for s in mi.mesh.get_surface_count():
			var mat := material_of(mi, s)
			if mat != null and placeholder(mi, mat, lim):
				flat.append("%s#%d %s" % [mi.name, s, _colour(mat)])
	return _row("avatar_placeholder", flat.is_empty(), str(flat.size()), "0", "untextured: " + ", ".join(flat) if not flat.is_empty() else "every material textured or allowed flat")


static func _colour(mat: Material) -> String:
	return "#" + (mat as BaseMaterial3D).albedo_color.to_html(false) if mat is BaseMaterial3D else mat.get_class()


# Each part pattern (a mesh node name, matchn) must match a visible mesh whose thinnest side is at least min_part_depth of its longest
# (a helmet, not a disc) and whose materials are not placeholders.
static func _parts(list: Array[MeshInstance3D], lim: Dictionary) -> Dictionary:
	var parts: Array = lim["parts"]
	if parts.is_empty():
		return _skip("avatar_parts", "no parts expected")
	var depth := float(lim["min_part_depth"])
	var bad := PackedStringArray()
	for pattern: Variant in parts:
		var found: Array[MeshInstance3D] = []
		for mi in list:
			if String(mi.name).matchn(str(pattern)):
				found.append(mi)
		if found.is_empty():
			bad.append("%s missing" % pattern)
			continue
		for mi in found:
			var size := world_box(mi).size
			var ratio := size[size.min_axis_index()] / maxf(size[size.max_axis_index()], 0.0001)
			if depth > 0.0 and ratio < depth:
				bad.append("%s flat (%.2f)" % [mi.name, ratio])
			for s in mi.mesh.get_surface_count():
				var mat := material_of(mi, s)
				if mat == null or placeholder(mi, mat, lim):
					bad.append("%s#%d placeholder" % [mi.name, s])
	return _row("avatar_parts", bad.is_empty(), str(bad.size()), "0", ", ".join(bad) if not bad.is_empty() else "%d parts present" % parts.size())


static func _height(list: Array[MeshInstance3D], lim: Dictionary) -> Dictionary:
	var want := float(lim["height_m"])
	if want <= 0.0:
		return _skip("avatar_height", "no height_m expected")
	if list.is_empty():
		return _row("avatar_height", false, "0", "%.2f" % want, "no meshes")
	var box := world_box(list[0])
	for mi in list:
		box = box.merge(world_box(mi))
	var tol := float(lim["height_tolerance"])
	var ok := tol <= 0.0 or absf(box.size.y - want) <= want * tol
	return _row("avatar_height", ok, "%.3f" % box.size.y, "%.2f +-%d%%" % [want, roundi(tol * 100.0)], "feet at y %.3f" % box.position.y)


static func _scale(avatar: Node3D, lim: Dictionary) -> Dictionary:
	var want := float(lim["scale"])
	var tol := float(lim["scale_tolerance"])
	if want <= 0.0 or tol <= 0.0:
		return _skip("avatar_scale", "off")
	var s := avatar.global_transform.basis.get_scale()
	var worst := maxf(absf(s.x - want), maxf(absf(s.y - want), absf(s.z - want)))
	return _row("avatar_scale", worst <= want * tol, "%.3f,%.3f,%.3f" % [s.x, s.y, s.z], "%.2f +-%d%%" % [want, roundi(tol * 100.0)])

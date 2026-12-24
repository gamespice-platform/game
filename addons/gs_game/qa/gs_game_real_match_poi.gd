extends RefCounted

## The prop-by-name search behind --poi of [code]gs_game_real_match.gd[/code]. Tool-only.


## The world position of the prop named [param spec] ("lib/dm_carsedan", "dm_carsedan#2"): the centre of the Nth visible node in the
## loaded world whose name matches, or INF (with an error naming the candidates) when none does.
static func find(root: Window, spec: String, tag: String) -> Vector3:
	var want := spec
	var nth := 0
	if "#" in spec:
		want = spec.get_slice("#", 0)
		nth = spec.get_slice("#", 1).to_int()
	want = want.get_file().get_basename().to_lower()
	var found: Array[Vector3] = []
	var seen: PackedStringArray = []
	for node: Node in root.find_children("*", "Node3D", true, false):
		var n3 := node as Node3D
		var key := String(n3.name).to_lower()
		if key.contains(want) and n3.is_visible_in_tree():
			# The outermost match only: a model's own child nodes carry its name too.
			if n3.get_parent() != null and String(n3.get_parent().name).to_lower().contains(want):
				continue
			var bounds := _node_bounds(n3)
			found.append(n3.global_transform * bounds.get_center() if bounds.size != Vector3.ZERO else n3.global_position)
		elif n3.get_parent() != null and String(n3.get_parent().name).to_lower() == "props" and seen.size() < 12:
			seen.append(String(n3.name))
	if nth < found.size():
		print("%s: poi %s -> %d matches, using #%d at %s" % [tag, spec, found.size(), nth, found[nth]])
		return found[nth]
	printerr("%s: poi '%s' matched %d nodes (wanted #%d); props nodes seen: %s" % [tag, spec, found.size(), nth, seen])
	return Vector3.INF


## [param n]'s meshes' bounds in its own space.
static func _node_bounds(n: Node3D) -> AABB:
	var box := AABB()
	var first := true
	for m: Node in n.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if mi.mesh == null:
			continue
		var b := (n.global_transform.affine_inverse() * mi.global_transform) * mi.get_aabb()
		box = b if first else box.merge(b)
		first = false
	return box

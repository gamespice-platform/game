extends Node

## The per-map edit layer: edits and undo, what a hostile file is refused for, equal documents being equal text, the prop catalogue, and placed props standing in the world with collision.

const CHECKS := 64

var _passed := 0
var _failed := 0
var _failures := PackedStringArray()


func _ready() -> void:
	GSLog.print_to_stdout = false
	GSLog.mirror_to_engine = false
	_run.call_deferred()


func _run() -> void:
	_test_edits()
	_test_groups()
	_test_refusals()
	_test_file()
	_test_world()
	_test_catalogue()
	await _test_props()
	var ran := _passed + _failed
	if ran != CHECKS:
		_failed += 1
		_failures.append("ran %d checks, expected %d" % [ran, CHECKS])
	print("map layer: %d passed, %d failed" % [_passed, _failed])
	for f in _failures:
		printerr("  FAIL: ", f)
	get_tree().quit(1 if _failed > 0 else 0)


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		_failures.append(what)


func _test_edits() -> void:
	var l := GSGameMapLayer.new("m")
	var seen: Array = []
	l.changed.connect(func(kind: String, id: String, item: Dictionary) -> void: seen.append([kind, id, item.is_empty()]))
	var made := l.add_prop("crate", Vector3(1, 2, 3))
	_check(made.ok, "a prop is added")
	var id := str(made.value)
	_check(l.position_of("props", id) == Vector3(1, 2, 3), "it stands where it was put")
	_check(l.move("props", id, Vector3(4, 5, 6)).ok and l.position_of("props", id) == Vector3(4, 5, 6), "it moves")
	_check(l.rotate("props", id, Vector3(0, 90, 0)).ok and l.item("props", id)["rot"] == [0.0, 90.0, 0.0], "it turns")
	_check(l.scale("props", id, Vector3(2, 2, 2)).ok and l.item("props", id)["scale"] == [2.0, 2.0, 2.0], "it is resized")
	var spawn := l.add("spawns", {"pos": [0, 1, 0], "team": "1"})
	_check(spawn.ok and l.rotate("spawns", str(spawn.value), Vector3(0, 270, 0)).ok, "a spawn is added and turned")
	_check(is_equal_approx(float(l.item("spawns", str(spawn.value))["yaw"]), -90.0), "a spawn keeps one yaw")
	var zone := l.add("zones", {"pos": [0, 0, 0], "zone": "start"})
	_check(zone.ok and l.scale("zones", str(zone.value), Vector3(8, 3, 8)).ok and l.item("zones", str(zone.value))["size"] == [8.0, 3.0, 8.0], "a zone is resized in metres")
	_check(not l.rotate("zones", str(zone.value), Vector3.UP).ok, "a zone does not turn")
	_check(l.count() == 3 and l.list().size() == 3 and l.list("props")[0]["id"] == id, "the list names every item")
	_check(l.remove("props", id).ok and not l.has_item("props", id), "a prop is deleted")
	_check(seen.back() == ["props", id, true], "a deletion is announced as an empty item")
	_check(not l.remove("props", id).ok, "it cannot be deleted twice")
	_check(l.undo().ok and l.item("props", id)["scale"] == [2.0, 2.0, 2.0], "undo brings it back as it was")
	_check(l.redo().ok and not l.has_item("props", id), "redo deletes it again")
	while l.can_undo():
		var _u := l.undo()
	_check(l.count() == 0, "undoing everything leaves nothing")
	while l.can_redo():
		var _r := l.redo()
	_check(l.count() == 2, "redoing everything ends where it was")


func _test_groups() -> void:
	var l := GSGameMapLayer.new("m")
	var a := str(l.add_prop("crate", Vector3.ZERO).value)
	var b := str(l.add_prop("barrel", Vector3.ONE).value)
	l.begin_group()
	var _a := l.move("props", a, Vector3(9, 0, 0))
	var _b := l.move("props", b, Vector3(9, 0, 1))
	l.end_group()
	var ops := l.undo()
	_check((ops.value as Array).size() == 2 and l.position_of("props", a) == Vector3.ZERO and l.position_of("props", b) == Vector3.ONE, "a group is one undo step")
	var copy := l.copy_item("props", a, Vector3(2, 0, 0))
	_check(copy.ok and l.position_of("props", str(copy.value)) == Vector3(2, 0, 0), "a copy stands beside it")
	var _c := l.undo()
	_check(l.count("props") == 2, "a copy is one undo step")
	l.undo_limit = 1
	var _d := l.move("props", a, Vector3(1, 0, 0))
	var _e := l.move("props", a, Vector3(2, 0, 0))
	var _f := l.undo()
	_check(l.position_of("props", a) == Vector3(1, 0, 0) and not l.can_undo(), "undo_limit drops the oldest step")


func _test_refusals() -> void:
	var l := GSGameMapLayer.new("m")
	_check(not l.add_prop("../../secret", Vector3.ZERO).ok, "a prop id cannot climb")
	_check(not l.add_prop("res://x.tscn", Vector3.ZERO).ok, "a prop id cannot be a path")
	_check(not l.add("props", {"prop": "crate", "pos": [0, 0]}).ok, "a short position is refused")
	_check(not l.add("props", {"prop": "crate", "pos": [0, NAN, 0]}).ok, "a NaN is refused")
	_check(not l.add_prop("crate", Vector3.ZERO, Vector3.ZERO, Vector3(1, 0, 1)).ok, "a zero scale is refused")
	_check(not l.add("rockets", {"pos": [0, 0, 0]}).ok, "an unknown kind is refused")
	_check(not l.add("weapons", {"pos": [0, 0, 0]}).ok, "a weapon spawn needs a weapon")
	var deep: Variant = 1
	for i in 20:
		deep = [deep]
	_check(not l.add("entities", {"origin": deep}).ok, "deep nesting is refused")
	_check(l.count() == 0, "nothing refused was kept")
	var both := l.apply_ops([{"kind": "props", "id": "a", "item": {"prop": "crate", "pos": [0, 0, 0]}}, {"kind": "props", "id": "b", "item": {}}, {"kind": "nope", "id": "c", "item": {"pos": [0, 0, 0]}}])
	_check(not both.ok and l.count() == 0, "a batch with one bad edit changes nothing")
	l.max_items = 1
	_check(l.add_prop("crate", Vector3.ZERO).ok and not l.add_prop("crate", Vector3.ZERO).ok, "max_items stops the next one")


func _test_file() -> void:
	var a := GSGameMapLayer.new("m")
	var _1 := a.apply_ops([{"kind": "props", "id": "one", "item": {"prop": "crate", "pos": [1, 2, 3]}}, {"kind": "spawns", "id": "s", "item": {"pos": [0, 0, 0]}}])
	var b := GSGameMapLayer.new("m")
	var _2 := b.apply_ops([{"kind": "spawns", "id": "s", "item": {"pos": [0.0, 0.0, 0.0]}}, {"kind": "props", "id": "one", "item": {"pos": [1.0, 2.0, 3.0], "prop": "crate"}}])
	_check(a.to_text() == b.to_text(), "equal documents are equal text whatever the order")
	var c := GSGameMapLayer.new()
	_check(c.load_text(a.to_text()).ok and c.count() == 2, "the file loads")
	c.map_id = "m"
	_check(c.to_text() == a.to_text(), "a trip through the file changes nothing")
	_check(not c.load_text("[1]").ok and not c.load_text("{").ok and not c.load_dict({"format": "other"}).ok, "another file is refused")
	_check(not c.load_dict({"format": GSGameMapLayer.FORMAT, "version": 99}).ok, "a newer version is refused")
	_check(c.count() == 2, "a refused file leaves the layer alone")
	c.max_bytes = 10
	_check(not c.load_text(a.to_text()).ok, "max_bytes refuses a larger file")


func _test_world() -> void:
	var l := GSGameMapLayer.new("m")
	_check(l.set_world_patch({"ops": [{"op": "set", "list": "spawns", "index": 0, "match": {"at": [0, 0, 0]}, "set": {"team": "red"}}]}).ok, "the world editor's patch is taken")
	var made := l.add("control_points", {"id": 7, "position": [1, 0, 0], "origin": [1, 0, 0]})
	_check(made.ok, "a control point is added")
	var patch := l.world_patch()
	_check(patch["format"] == "gs-world-edits" and (patch["ops"] as Array).size() == 2, "both go into one world patch")
	var script := "res://addons/gs_spawn/edit/gs_spawn_world_patch.gd"
	var world := {"format": "x", "spawns": [{"at": [0.0, 0.0, 0.0], "classname": "s"}], "control_points": [], "volumes": [], "entities": []}
	var done: Dictionary = (load(script) as GDScript).call(&"apply", world, patch)
	_check(int(done["applied"]) == 2 and (world["control_points"] as Array).size() == 1, "GameSpice Spawn applies it")
	_check(l.move("control_points", str(made.value), Vector3(5, 0, 0)).ok and l.position_of("control_points", str(made.value)) == Vector3(5, 0, 0), "a control point moves")


func _test_catalogue() -> void:
	var c := GSGamePropCatalogue.make()
	_check(c.size() >= 40, "the installed props are listed (%d)" % c.size())
	_check(c.has("crate") and not c.entry("crate").is_empty(), "crate is one of them")
	_check(c.categories().has("food") and c.search("", "food").size() > 1, "a folder is a category")
	_check(c.search("CRATE").size() >= 2, "search ignores case")
	var node := c.instance("crate")
	_check(node != null, "a prop gives a node")
	if node != null:
		node.free()
	_check(c.instance("no-such-prop") == null, "an unknown prop gives none")
	var props := GSGameMapLayerProps.new()
	props.catalogue = c
	var off := ""
	var most := 0
	for e: Dictionary in c.search():
		var want := AABB()
		var have := AABB()
		props.exact = true
		for mesh in props._meshes_of(str(e["id"])):
			want = _grown(want, mesh)
		props.exact = false
		for mesh in props._meshes_of(str(e["id"])):
			have = _grown(have, mesh)
			most = maxi(most, mesh.size())
		if (want.position - have.position).length() > 0.05 or (want.end - have.end).length() > 0.05:
			off += " %s(%s, %s)" % [e["id"], want, have]
	_check(off.is_empty() and most > 0, "every prop's hull is as big as the prop (up to %d corners)%s" % [most, off])
	var shrunk := ""
	var all := 0
	var fewer := 0
	for e: Dictionary in c.search():
		var full := AABB()
		var cut := AABB()
		for mesh in props._meshes_of(str(e["id"])):
			full = _grown(full, mesh)
			all += mesh.size()
		for shape in props._shapes_of(str(e["id"]), Vector3.ONE):
			var points := (shape as ConvexPolygonShape3D).points
			cut = _grown(cut, points)
			fewer += points.size()
		if not full.is_equal_approx(cut):
			shrunk += " %s(%s, %s)" % [e["id"], full, cut]
	_check(shrunk.is_empty() and fewer > 0 and fewer < all / 2, "collision hulls keep the prop's box with under half the corners (%d of %d)%s" % [fewer, all, shrunk])
	props.hull_tolerance = 0.0
	var kept := 0
	for e: Dictionary in c.search():
		for shape in props._shapes_of(str(e["id"]), Vector3.ONE):
			kept += (shape as ConvexPolygonShape3D).points.size()
	_check(kept == all, "hull_tolerance 0 keeps every corner (%d)" % kept)
	props.free()


func _grown(box: AABB, points: PackedVector3Array) -> AABB:
	var out := box if box.has_surface() else AABB(points[0], Vector3.ZERO)
	for p in points:
		out = out.expand(p)
	return out


func _test_props() -> void:
	var l := GSGameMapLayer.new("m")
	var id := str(l.add_prop("crate", Vector3(10, 0, 10)).value)
	var _far := l.add_prop("crate", Vector3(300, 0, 10), Vector3.ZERO, Vector3(3, 3, 3))
	var ghost := str(l.add_prop("crate", Vector3(20, 0, 10), Vector3.ZERO, Vector3.ONE, false).value)
	var props := GSGameMapLayerProps.new()
	add_child(props)
	props.bind(l, GSGamePropCatalogue.make())
	_check(props.cell_count() == 2, "far props are in cells of their own")
	await _settle()
	var hit := _ray(Vector3(10, 50, 10))
	_check(not hit.is_empty() and props.prop_at(hit["collider"], int(hit["shape"])) == id, "a ray hits the prop and names it")
	_check(_ray(Vector3(20, 50, 10)).is_empty(), "a prop without collision is walked through")
	var small: float = (hit.get("position", Vector3.ZERO) as Vector3).y
	var tall: float = (_ray(Vector3(300, 50, 10)).get("position", Vector3.ZERO) as Vector3).y
	_check(small > 0.0 and absf(tall - small * 3.0) < 0.01, "a scaled prop collides at its size (%.2f, %.2f)" % [small, tall])
	var _m := l.move("props", id, Vector3(100, 0, 10))
	await _settle()
	_check(_ray(Vector3(10, 50, 10)).is_empty() and not _ray(Vector3(100, 50, 10)).is_empty(), "a moved prop collides only where it is now")
	var _r := l.remove("props", ghost)
	await _settle()
	_check(props.cell_count() == 2, "an emptied cell is gone")
	l.clear()
	_check(props.cell_count() == 0 and props.get_child_count() == 0, "clearing the layer takes everything out")
	for i in 100:
		var _p := l.add_prop("crate", Vector3(i * 4, 0, 0))
	props.frame_ms = 0.001  # a prop a frame
	props.rebuild()
	_check(props.building() and props.cell_count() == 0, "a large layer is not built in the frame it opens")
	var ids := l.table("props").keys()
	var _m2 := l.move("props", str(ids[60]), Vector3(1000, 0, 0))
	var _r2 := l.remove("props", str(ids[70]))
	await _settle()
	_check(props.building() and props.cell_count() > 0, "it is built over the frames that follow")
	props.flush()
	await _settle()
	_check(not props.building() and props._cell_of.size() == 99, "every prop still in the layer is built once (%d)" % props._cell_of.size())
	_check(_ray(Vector3(240, 50, 0)).is_empty() and _ray(Vector3(280, 50, 0)).is_empty() and not _ray(Vector3(1000, 50, 0)).is_empty(), "one moved or removed while it was waiting is where the layer says")
	props.free()


func _ray(from: Vector3) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * 100.0)
	return get_viewport().world_3d.direct_space_state.intersect_ray(q)


func _settle() -> void:
	for i in 3:
		await get_tree().physics_frame

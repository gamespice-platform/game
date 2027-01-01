extends Node

## Prop physics in the map editor: a map's own prop and a placed one made static, physical or explosive; saved, reopened, undone, and present in the phys_props rows a game spawns; placed props riding GameSpice Props' bodies. Skips when GameSpice Spawn is not linked.

const CHECKS := 37
const ROOT := "user://map_phys_test"
const LAYERS := ROOT + "/layers"
const EditWorld := preload("res://addons/gs_game/runtime/gs_game_map_edit_world.gd")
const Provider := preload("res://addons/gs_game/runtime/gs_game_map_edit_world_provider.gd")
const PropsProvider := preload("res://addons/gs_game/runtime/gs_game_map_edit_props.gd")
const Phys := preload("res://addons/gs_game/core/gs_game_map_phys.gd")
const FIELD := "res://addons/gs_props/runtime/gs_prop_phys_field.gd"
const BARREL := {"kind": "barrel", "mass": 40.0, "health": 25.0, "material": "metal", "explode": {"damage": 150.0, "radius": 6.0, "force": 12.0}}

## The document's static boxes: a floor, the barrel's own, the crate's own.
const SOLIDS := [[0.0, -1.0, 0.0, 50.0, 1.0, 50.0, 0.0], [4.0, 0.5, 0.0, 0.6, 1.0, 0.6, 0.0], [8.0, 0.5, 0.0, 1.0, 1.0, 1.0, 0.0]]

var _passed := 0
var _failures := PackedStringArray()
var _world_path := ROOT + "/worlds/t1/t1.json"
var _told: Array = []


## The hook a game's map node has.
func map_phys_changed(map_id: String, authority: bool) -> void:
	_told.append([map_id, authority])


func _ready() -> void:
	GSLog.print_to_stdout = false
	GSLog.mirror_to_engine = false
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failures.append(what)


static func fixture() -> Dictionary:
	return {"format": "gs-bsp-mesh", "map": "t1", "meshes": [], "spawns": [], "control_points": [], "volumes": [], "entities": [], "props": [
		{"model": "props/barrel.mdl", "at": [4.0, 0.0, 0.0], "yaw": 0.0, "stand_in": "barrel", "phys": BARREL.duplicate(true), "collide": {"at": [4.0, 0.5, 0.0], "box": [0.6, 1.0, 0.6]}},
		{"model": "props/crate.mdl", "at": [8.0, 0.0, 0.0], "yaw": 0.0, "stand_in": "crate", "collide": {"at": [8.0, 0.5, 0.0], "box": [1.0, 1.0, 1.0]}},
		{"model": "props/cliff.mdl", "at": [20.0, 0.0, 0.0], "yaw": 0.0}]}


## The game document's rows the converter made from the fixture: the barrel only.
static func base_rows() -> Array:
	return [{"model": "props/barrel.mdl", "at": [4.0, 0.0, 0.0], "yaw": 0.0, "stand_in": "barrel", "phys": BARREL.duplicate(true), "drop": [1], "prop": 0, "size": [0.6, 1.0, 0.6], "middle": [4.0, 0.5, 0.0]}]


func _run() -> void:
	if not EditWorld.available():
		print("gs-spawn is not linked: skipped")
		get_tree().quit(0)
		return
	add_to_group(Phys.HOOK_GROUP)
	for old: String in [ROOT + "/worlds/t1/t1.edits.json", GSGameMapLayers.file_in(LAYERS, "t1")]:
		DirAccess.remove_absolute(old)
	DirAccess.make_dir_recursive_absolute(ROOT + "/worlds/t1")
	var f := FileAccess.open(_world_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(fixture()))
	f.close()
	await _map_props()
	await _reopened()
	await _placed()
	_finish()


func _layers() -> GSGameMapLayers:
	var node := GSGameMapLayers.new()
	node.dir = LAYERS
	node.save_delay = 0.0
	add_child(node)
	_check(node.open("t1").ok, "the map's layer opens")
	return node


func _rows() -> Array:
	return GSGameMapLayers.phys_rows(base_rows(), "t1", SOLIDS, true, LAYERS)


func _map_props() -> void:
	var layers := _layers()
	var ed := EditWorld.new()
	add_child(ed)
	_check(ed.open(_world_path).is_empty(), "the world opens")
	var tab := Provider.new(ed)
	var keys: PackedStringArray = ed.doc.call(&"keys", "props")
	var barrel := "props/" + keys[0]
	var crate := "props/" + keys[1]
	_check(_value(tab, barrel, "phys_on") == true and _value(tab, barrel, "phys_explode") == true, "a converted barrel shows as physical and explosive")
	_check(_value(tab, crate, "phys_on") == false, "a crate without phys shows as static")
	_check(tab.call(&"outline", crate).has_volume(), "a map prop has an outline to click")
	_check(_rows() == base_rows(), "nothing edited leaves the document's rows")
	_told.clear()
	_check(tab.set_property(crate, "phys_on", true), "a static crate is made physical")
	await get_tree().process_frame
	_check(_told == [["t1", true]], "the game is told once that the map's physics changed")
	var rows := _rows()
	_check(rows.size() == 2 and rows[1]["prop"] == 1 and rows[1]["stand_in"] == "crate", "the crate reaches the rows a game spawns")
	_check(rows.size() == 2 and rows[1]["drop"] == [2], "with its own static box dropped, and no other")
	_check(tab.set_property(crate, "phys_explode", true) and tab.set_property(crate, "phys_mass", 80.0), "it explodes, and weighs 80 kg")
	rows = _rows()
	_check(rows[1]["phys"].has("explode") and float(rows[1]["phys"]["mass"]) == 80.0 and float(rows[1]["phys"]["health"]) > 0.0, "the row says so, with health to lose")
	_check(tab.set_property(barrel, "phys_explode", false) and not _rows()[0]["phys"].has("explode"), "a barrel is made not to explode")
	_check(tab.set_property(barrel, "phys_on", false), "a barrel is made static")
	rows = _rows()
	_check(rows.size() == 1 and rows[0]["prop"] == 1, "the static barrel leaves the rows")
	_check(tab.undo() and _rows().size() == 2 and not _rows()[0]["phys"].has("explode"), "undo brings it back as it was")
	_check(tab.redo() and _rows().size() == 1, "redo takes it out again")
	_check(not tab.set_property("props/" + keys[2], "phys_on", true), "a prop with no body to move is refused")
	_check(tab.save().is_empty() and FileAccess.file_exists(ROOT + "/worlds/t1/t1.edits.json"), "saving writes the edits file")
	ed.queue_free()
	layers.queue_free()
	await get_tree().process_frame


func _reopened() -> void:
	_check(_rows().size() == 1 and _rows()[0]["prop"] == 1, "a server with no layer node reads the saved layer")
	var world := fixture()
	var patched := GSGameMapLayers.patch_world(world, "t1", LAYERS)
	_check(patched.ok and typeof(world["props"][0].get("phys_edit")) == TYPE_BOOL and world["props"][1].get("phys_edit") is Dictionary, "a freshly converted world takes the edits again")
	var ed := EditWorld.new()
	add_child(ed)
	_check(ed.open(_world_path).is_empty(), "the world reopens")
	var tab := Provider.new(ed)
	var keys: PackedStringArray = ed.doc.call(&"keys", "props")
	_check(_value(tab, "props/" + keys[0], "phys_on") == false, "the barrel is still static")
	_check(_value(tab, "props/" + keys[1], "phys_explode") == true and float(_value(tab, "props/" + keys[1], "phys_mass")) == 80.0, "the crate still explodes at 80 kg")
	ed.queue_free()
	await get_tree().process_frame


func _placed() -> void:
	var layers := _layers()
	var id := str(layers.layer.add_prop("crate", Vector3(0, 2, 6), Vector3(0, 30, 0)).value)
	_check(_rows().size() == 1, "a placed prop is static until told")
	var item: Dictionary = layers.layer.table(GSGameMapLayer.PROPS)[id].duplicate(true)
	item["phys"] = Phys.edited(Phys.edited(null, "phys_on", true), "phys_explode", true)
	_check(layers.layer.apply_ops([{"op": "set", "kind": "props", "id": id, "item": item}]).ok, "a placed prop takes physics")
	var rows := _rows()
	_check(rows.size() == 2 and rows[1]["layer"] == id and rows[1]["phys"].has("explode"), "it reaches the rows a game spawns")
	_check(layers.save().ok, "the layer saves")
	await _settle()
	_check(not _ray(6.0).is_empty(), "without a game's field it stands as a fixed prop")
	await _carried(layers, id, rows)
	layers.queue_free()
	await get_tree().process_frame
	_check(_rows().size() == 2 and _rows()[1]["size"] == rows[1]["size"], "a server with no layer node spawns the placed prop at its size")


func _carried(layers: GSGameMapLayers, id: String, rows: Array) -> void:
	var script := load(FIELD) as GDScript if ResourceLoader.exists(FIELD) else null
	if script == null or not script.call(&"available"):
		print("GameSpice Props' field is not here: 6 checks skipped")
		_passed += 6
		return
	var field: Node3D = script.new()
	add_child(field)
	field.call(&"build", rows, [])
	var body := field.call(&"body_of", 1) as RigidBody3D
	_check(body != null, "the field makes a body for the placed prop")
	GSGameMapLayers.carry_phys(field, rows, "t1", true)
	await _settle()
	_check(layers.props.prop_at(body, 0) == id, "the editor picks the moving body as the prop")
	var hit := _ray(6.0)
	_check(hit.get("collider") == body, "only the body is hit where the prop stood")
	field.call(&"clear")
	await _settle()
	_check(_ray(6.0).is_empty(), "a broken body leaves no fixed prop behind")
	field.queue_free()
	await _settle()
	_check(not _ray(6.0).is_empty(), "with the field gone it is fixed again")
	_check(layers.props.prop_at(_ray(6.0)["collider"], int(_ray(6.0)["shape"])) == id, "and names itself")


func _ray(z: float) -> Dictionary:
	return get_viewport().world_3d.direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(0, 30, z), Vector3(0, -30, z)))


func _settle() -> void:
	for i in 3:
		await get_tree().physics_frame
	await get_tree().process_frame


func _value(tab: RefCounted, object_id: String, key: String) -> Variant:
	for row: Dictionary in tab.call(&"properties", object_id):
		if row["key"] == key:
			return row["value"]
	return null


func _finish() -> void:
	print("map phys: %d passed, %d failed" % [_passed, _failures.size()])
	for f in _failures:
		print("  FAILED: ", f)
	if _passed + _failures.size() != CHECKS:
		print("ERROR: %d checks ran, expected %d" % [_passed + _failures.size(), CHECKS])
	get_tree().quit(0 if _failures.is_empty() and _passed == CHECKS else 1)

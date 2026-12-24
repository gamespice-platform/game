extends Node

## The map editor's Vehicles tab: place, move, inspect, delete, undo, save and live apply.

const CHECKS := 14
const Pads := preload("res://addons/gs_game/runtime/gs_game_map_edit_vehicle_pads.gd")

var _passed := 0
var _failures := PackedStringArray()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failures.append(what)


func _ready() -> void:
	print("gs-game: map editor vehicle pads")
	var doc := "user://pads_world.json"
	var beside := "user://pads_world.pads.json"
	DirAccess.remove_absolute(beside)
	FileAccess.open(doc, FileAccess.WRITE).store_string("{}")

	var none := Pads.new(func() -> String: return "", func() -> Array: return ["tank"])
	_check(not none.refuse_reason().is_empty(), "no world document, no tab")
	_check(not Pads.new(func() -> String: return doc, func() -> Array: return []).refuse_reason().is_empty(), "no vehicle, no tab")

	var pads := Pads.new(func() -> String: return doc, func() -> Array: return ["tank", {"id": "jet", "label": "Fast Jet"}])
	var live: Array = [[]]
	pads.applied.connect(func(list: Array) -> void: live[0] = list)
	pads.attach({})
	_check(pads.refuse_reason().is_empty() and pads.kinds().size() == 2, "the game's vehicles are the palette")

	var first := pads.create("tank", Vector3(1, 0, 2), Vector3(-1, 0, 0))
	_check(first == "pad_1" and pads.placement(first)["yaw"] == 90.0, "a pad is placed facing the camera")
	_check(pads.create("plane", Vector3.ZERO, Vector3.FORWARD) == "", "of a vehicle there is")
	_check(pads.place(first, {"pos": Vector3(4, 0, 2), "yaw": 45.0}) and pads.rows()[0]["pos"] == Vector3(4, 0, 2), "it moves and turns")
	_check(pads.set_property(first, "team", "red") and pads.set_property(first, "respawn_sec", 12.0)
		and pads.set_property(first, "enabled", false), "its fields are set")
	_check(live[0].size() == 1 and live[0][0]["team"] == "red" and live[0][0]["respawn_sec"] == 12.0, "and applied live")
	var second := pads.duplicate_object(first, Vector3(9, 0, 9))
	_check(pads.remove(second) and pads.list().size() == 1, "duplicate and delete")
	_check(pads.undo() and pads.list().size() == 2 and pads.redo() and pads.list().size() == 1, "undo and redo")
	_check(pads.dirty() and pads.save() == "" and not pads.dirty() and FileAccess.file_exists(beside), "saved beside the world")

	pads.detach()
	pads.attach({})
	_check(pads.list().size() == 1 and pads.list()[0]["team"] == "red" and pads.list()[0]["enabled"] == false, "and read back")
	pads.remove(first)
	pads.detach()
	_check(live[0].size() == 1, "closing with edits it discards puts the saved pads back")
	pads.attach({})
	_check(pads.import_text("[]") != "" and pads.import_text(pads.export_text()) == "", "import takes its own export only")

	DirAccess.remove_absolute(doc)
	DirAccess.remove_absolute(beside)
	for f in _failures:
		print("  FAIL ", f)
	var ran := _passed + _failures.size()
	print("map edit vehicle pads: %d passed, %d failed" % [_passed, _failures.size() + int(ran != CHECKS)])
	get_tree().quit(1 if ran != CHECKS or not _failures.is_empty() else 0)

extends Node

## The map editor's Vehicles tab: place, move, inspect, delete, undo, save and live apply.

const CHECKS := 25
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
	_check(pads.refuse_reason().is_empty() and pads.kinds().size() == 3 and pads.kinds()[0]["id"] == "random", "random and the game's vehicles are the palette")

	var first := pads.create("tank", Vector3(1, 0, 2), Vector3(-1, 0, 0))
	_check(first == "pad_1" and pads.call(&"placement", first)["yaw"] == 90.0, "a pad is placed facing the camera")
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

	_ranges_and_random(pads)

	var map: Array = [doc]
	var asked: Array = [0]
	var two := Pads.new(func() -> String: return map[0], func() -> Array:
		asked[0] += 1
		return ["tank"])
	two.teams_fn = func() -> Array: return ["1", {"id": "2", "label": "Blue"}]
	two.applied.connect(func(list: Array) -> void: live[0] = list)
	two.attach({})
	var red := two.create("tank", Vector3.ZERO, Vector3.FORWARD)
	two.set_property(red, "team", "2")
	two.rows()
	two.kinds()
	_check(asked[0] == 1, "the vehicles are asked for once while the editor is open")
	var team: Dictionary = two.properties(red)[1]
	_check(team["type"] == Pads.TYPE_CHOICE and team["options"].size() == 3 and team["options"][2] == {"value": "2", "label": "Blue"},
		"a game's teams are a choice")
	two.set_property(red, "team", "9")
	_check(two.properties(red)[1]["options"].any(func(o: Dictionary) -> bool: return o["value"] == "9"), "a team it does not have is still shown")
	live[0] = ["untouched"]
	map[0] = "user://pads_other.json"
	two.detach()
	_check(live[0] == ["untouched"], "closing after a map change puts nothing in force")
	map[0] = doc
	two.attach({})
	var odd := '{"vehicle_pads":[{"id":"a","vehicle":"tank","pos":[0,0,0],"team":2,"yaw":null,"enabled":"yes"}]}'
	_check(two.import_text(odd) == "" and two.list()[0]["team"] == "2" and two.list()[0]["yaw"] == 0.0 and two.list()[0]["enabled"] == true,
		"a field of the wrong type is its default")
	_check(two.import_text('{"vehicle_pads":[{"id":"a","vehicle":"tank","pos":[0,"x",0]}]}') != "", "a position that is no position is refused")
	two.detach()

	DirAccess.remove_absolute(doc)
	DirAccess.remove_absolute(beside)
	for f in _failures:
		print("  FAIL ", f)
	var ran := _passed + _failures.size()
	print("map edit vehicle pads: %d passed, %d failed" % [_passed, _failures.size() + int(ran != CHECKS)])
	get_tree().quit(1 if ran != CHECKS or not _failures.is_empty() else 0)


## Random pads, player ranges, and a map emptied of pads.
func _ranges_and_random(pads: Pads) -> void:
	pads.attach({})

	var any := pads.create("random", Vector3(3, 0, 3), Vector3.FORWARD)
	_check(pads.properties(any)[1]["key"] == "category" and pads.set_property(any, "category", "air")
		and not pads.set_property(any, "category", "sky"), "a random pad says what it picks from")
	pads.set_property(any, "max_players", 8.0)
	_check(pads.set_property(any, "min_players", 12.0) and pads.list()[-1]["max_players"] == 12.0
		and pads.rows()[-1]["name"] == "Random vehicle pad (12-12 players)", "a player range stays one a match can be in")
	_check(pads.save() == "", "saved with its new fields")
	pads.detach()
	pads.attach({})
	_check(pads.list()[-1]["category"] == "air" and pads.list()[-1]["min_players"] == 12.0 and not pads.dirty(),
		"which are read back")
	for pad in pads.list():
		pads.remove(pad["id"])
	pads.save()
	pads.detach()
	pads.attach({})
	_check(pads.list().is_empty(), "every pad removed and saved stays removed")
	pads.detach()

extends Node

## The map roam's walkable set (addons/gs_game/qa/gs_game_map_roam_reach.gd): floor a path from a spawn reaches is kept,
## a roof that only lies next to it is not. The nav is a stand-in (gs-bot is not part of this addon's CI).

const Reach := preload("res://addons/gs_game/qa/gs_game_map_roam_reach.gd")
const Roam := preload("res://addons/gs_game/qa/gs_game_map_roam.gd")


class FakeNav:
	## Points at this height or above the stairs have no way up to them.
	var roof_y: float = 2.5
	var stairs_x: float = 20.0

	func closest(at: Vector3) -> Vector3:
		return at

	func path_length(from: Vector3, to: Vector3) -> float:
		if to.y >= roof_y and to.x < stairs_x:
			return INF
		return from.distance_to(to)

	func island_at(at: Vector3) -> int:
		return 1 if at.y >= roof_y else 0


## A map too large for the path search, which finds nothing; the islands still know.
class LargeNav extends FakeNav:
	func path_length(_from: Vector3, _to: Vector3) -> float:
		return INF

	func joined(from: Vector3, to: Vector3) -> bool:
		return super.path_length(from, to) < INF


var _failed := 0


func _ready() -> void:
	var cells := {}
	for x in 8:
		cells[Vector3i(x, 0, 0)] = Vector3(x * 1.5 + 0.7, 0.0, 0.7)
	var roof := Vector3(4.6, 3.0, 0.7)
	cells[Vector3i(3, 2, 0)] = roof
	var upstairs := Vector3(30.0, 3.0, 0.7)
	cells[Vector3i(20, 2, 0)] = upstairs
	var spawns: Array[Vector3] = [Vector3(0.7, 0.0, 0.7)]
	var kept: Array = Reach.connected(cells, spawns, FakeNav.new())
	_check(not kept.has(roof), "a roof two cells above the floor, with no path to it, is left out")
	_check(kept.has(upstairs), "an upper floor a path reaches is kept, though no cell links it")
	_check(kept.size() == 9, "every floor cell is kept (%d of 9)" % kept.size())
	kept = Reach.connected(cells, spawns, LargeNav.new())
	_check(kept.size() == 9 and not kept.has(roof), "a nav with islands is asked those, not the path search (%d of 9)" % kept.size())
	var none: Array[Vector3] = []
	kept = Reach.connected(cells, none, FakeNav.new())
	_check(kept.has(cells[Vector3i(0, 0, 0)]) and not kept.has(roof), "with no spawn, the largest island's floor")
	var cache := {}
	var navy: Dictionary = Roam.navy_info(_plain(Color(0.1, 0.15, 0.35)), cache)
	var grey: Dictionary = Roam.navy_info(_plain(Color(0.6, 0.6, 0.6)), cache)
	_check(navy.get("navy", 0.0) > 0.9, "a navy texture with no resource path reads as navy")
	_check(grey.get("navy", 1.0) < 0.01, "a second one does not reuse the first one's answer")
	print("headless_map_roam: %d passed, %d failed" % [7 - _failed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _plain(colour: Color) -> ImageTexture:
	var img := Image.create(8, 8, false, Image.FORMAT_RGB8)
	img.fill(colour)
	return ImageTexture.create_from_image(img)


func _check(ok: bool, what: String) -> void:
	print("  %s %s" % ["ok  " if ok else "FAIL", what])
	_failed += int(not ok)

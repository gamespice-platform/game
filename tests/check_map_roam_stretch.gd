extends SceneTree
## godot --headless --path <project with addons/gs_game> -s <this file>: stretch is measured per texel, not per UV unit.


func _init() -> void:
	var roam: Variant = load("res://addons/gs_game/qa/gs_game_map_roam.gd")
	var ok: bool = roam != null and roam.can_instantiate()
	if ok:
		# a 4:1 image on a 4:1 wall is square texels; a square image on it is stretched 4:1
		ok = is_equal_approx(roam.texel_ratio(Vector3(4, 0, 0), Vector3(0, 1, 0), Vector2(1024, 256)), 1.0) \
				and is_equal_approx(roam.texel_ratio(Vector3(4, 0, 0), Vector3(0, 1, 0), Vector2(256, 256)), 4.0)
	print("check_map_roam_stretch: %s" % ("PASS" if ok else "FAIL"))
	quit(0 if ok else 1)

extends Node
## Screenshots of a game's Play Solo and Self-Host pages, one per game mode, as the native build opens them.
## Takes no user arguments: the native start scene goes straight into the game when it is given any.
##   gpu.sh shot <game> xvfb-run -a -s "-screen 0 1152x648x24" godot --path . --resolution 1152x648 \
##       res://addons/gs_game/qa/gs_game_start_shot.tscn
## Saves screenshots/start_pages/<solo|host>_<mode>[_options].png, the second with the page scrolled to its end, and
## solo_<mode>_maps_<n>.png down a map list longer than its view, and prints
## what each page offers and the maps without a picture of the game's own. Tool only: no game loads it.

const START := "res://addons/gs_menu/launch/gs_native_start.tscn"
const CONTENT := preload("../runtime/gs_game_start_content.gd")
const OUT := "screenshots/start_pages"
const MOST_VIEWS := 14


func _ready() -> void:
	get_tree().create_timer(420.0, true, false, true).timeout.connect(func() -> void:
		print("not ok the start pages did not finish")
		get_tree().quit(1))
	_run.call_deferred()


func _run() -> void:
	var scene := load(START) as PackedScene
	if scene == null:
		print("not ok no native start scene")
		get_tree().quit(1)
		return
	var start: Control = scene.instantiate()
	add_child(start)
	await _wait(1.0)
	var content := get_tree().root.get_node_or_null(CONTENT.NODE_NAME)
	if content != null:
		await content.call(&"wait_listed", 90.0)
	await _wait(1.0)
	var rows: Array = start.call(&"_rows")
	var bare := PackedStringArray()
	for row: Dictionary in rows:
		var id := str(row["id"])
		if id != "" and CONTENT.held_picture(CONTENT.OWN_PREVIEWS, id) == null:
			var _added := bare.append(id)
	print("MAPS %d listed, %d without a game picture: %s" % [maxi(0, rows.size() - 1), bare.size(), ",".join(bare)])
	var menu: Control = start.get(&"_menu")
	var data: Dictionary = start.get(&"_data")
	var _made := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://" + OUT))
	for kind: String in ["solo", "host"]:
		for mode: Dictionary in data.get("modes", []):
			if str(mode.get("only", kind)) != kind:
				continue
			await _page(menu, rows, kind, str(mode["id"]))
	get_tree().quit(0)


func _page(menu: Control, rows: Array, kind: String, mode: String) -> void:
	menu.call(&"open_page", "play", {"mode": kind, "game_mode": mode, "map": _map_for(rows, mode)})
	await _wait(5.0)
	var page: Control = menu.call(&"_view", "play")
	var offered := PackedStringArray()
	var fields: Dictionary = page.get(&"_fields")
	for key: String in fields:
		if (fields[key] as Control).visible:
			var _added := offered.append(key)
	print("PAGE %s %s options: %s" % [kind, mode, ",".join(offered)])
	await _save("%s_%s" % [kind, mode])
	if kind == "solo":
		await _map_list(page, mode)
	for node: Node in page.find_children("*", "ScrollContainer", true, false):
		var scroll := node as ScrollContainer
		if scroll.is_visible_in_tree() and scroll.find_children("*", "OptionButton", true, false).size() > 0:
			scroll.scroll_vertical = int(scroll.get_v_scroll_bar().max_value)
	await _wait(0.5)
	await _save("%s_%s_options" % [kind, mode])


## Every card of a long map list: the picker draws and fetches only what is in view.
func _map_list(page: Control, mode: String) -> void:
	var list := page.find_child("Maps", true, false) as ScrollContainer
	if list == null or not list.is_visible_in_tree():
		return
	var bar := list.get_v_scroll_bar()
	var top := list.scroll_vertical
	for view in MOST_VIEWS:
		var at := view * bar.page * 0.9
		if bar.max_value <= bar.page or at >= bar.max_value - bar.page * 0.1:
			break
		list.scroll_vertical = int(at)
		await _wait(3.0)
		await _save("solo_%s_maps_%02d" % [mode, view])
	list.scroll_vertical = top


## The first published map of the mode that has a picture, so the footer shows one.
func _map_for(rows: Array, mode: String) -> String:
	for row: Dictionary in rows:
		var modes: Array = row.get("modes", [])
		var kind := str(row.get("map_kind", ""))
		var hosts := modes.has(mode) if not modes.is_empty() else kind in ["", mode]
		if str(row.get("id", "")) != "" and hosts and CONTENT.held_picture(CONTENT.OWN_PREVIEWS, str(row["id"])) != null:
			return str(row["id"])
	return ""


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds, true, false, true).timeout


func _save(name_of: String) -> void:
	await RenderingServer.frame_post_draw
	var path := "res://%s/%s.png" % [OUT, name_of]
	if get_viewport().get_texture().get_image().save_png(ProjectSettings.globalize_path(path)) != OK:
		print("not ok could not save " + path)

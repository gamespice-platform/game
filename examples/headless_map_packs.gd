extends Node

## GSGameMapPacks: the packs a game declares, the maps their manifests list, fetching one, downloading all, and follow().

const ROOT := "user://headless_map_packs"

var _passed := 0
var _failed := 0


## Stands in for GameSpice Cloud: `gamemann/demo-maps` lists dust and nuke, and only dust has a pack of its own.
class Cloud extends Node:
	var _started := true
	var ensured := PackedStringArray()
	## Whether the bottom-right bar was up in play during each ensure().
	var bar_up: Array[bool] = []
	## Holds the bulk pack's ensure() open.
	var slow := false

	func resolve_manifest(_id: StringName, _version: String) -> GSResult:
		var manifest := Manifest.new()
		manifest.provides = {"entries": [{"kind": "map", "id": "dust", "name": "Dust"}, {"kind": "map", "id": "nuke"},
			{"kind": "prop", "id": "crate"}, {"kind": "map", "id": "../up"}]}
		return GSResult.success(manifest)

	func ensure(id: StringName, _version: String, _groups: PackedStringArray) -> GSResult:
		ensured.append(String(id))
		var bar := GSBusyIndicator.current()
		bar_up.append(bar != null and bar.is_showing())
		while slow and id == &"gamemann/demo-maps":
			await get_tree().process_frame
		DirAccess.make_dir_recursive_absolute(mount_prefix_for(id, _version).path_join("maps"))
		return GSResult.success(null)

	func mount_prefix_for(id: StringName, version: String) -> String:
		return "%s/%s/%s" % [ROOT, String(id), version]


class Manifest extends RefCounted:
	var provides: Dictionary = {}


func _ready() -> void:
	GSLog.set_level(GSLog.Level.FATAL)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		print("  FAIL ", what)


func _run() -> void:
	print("gs-game: map packs")
	GSRegistry.clear()
	GSPaths.remove_tree(ROOT)
	GSGameMapPacks.prefs_path = ROOT.path_join("prefs.cfg")
	DirAccess.make_dir_recursive_absolute(ROOT)

	_check(GSGameMapPacks.install(self) == null, "a project that declares no packs gets no host")
	var source: String = (GSGameMapPacks as GDScript).source_code
	var typed := RegEx.create_from_string("(?m)^[^#\\n]*\\bGSGameClient\\b")
	_check(source.length() > 0 and typed.search(source) == null, "the host names no GSGameClient: the type cycle costs 11 MB")
	_check(GSGameMapPacks.per_map_key("gamemann/demo-maps", "dust") == "gamemann/dust", "a map's own pack id")
	_check(GSGameMapPacks.per_map_key("gamemann/demo-maps", "../x") == "", "a bad map id has none")

	const START_CONTENT := preload("../addons/gs_game/runtime/gs_game_start_content.gd")
	_check(Image.create(4, 2, false, Image.FORMAT_RGB8).save_jpg(ROOT.path_join("dust.jpg")) == OK, "a raw picture is written")
	var marker := FileAccess.open(ROOT.path_join("dust.jpg.import"), FileAccess.WRITE)
	marker.store_string("[remap]\n\nimporter=\"keep\"\n")  # As the games' own pack map pictures have.
	marker.close()
	var picture: Texture2D = START_CONTENT.held_picture(ROOT, "dust")
	_check(picture != null and picture.get_width() == 4, "a pack map's picture held by the build is read")
	_check(START_CONTENT.held_picture(ROOT, "nuke") == null, "a map without one has none")
	_check(START_CONTENT.held_picture(ROOT + "/maps", "../dust") == null, "a map id cannot leave the folder")
	_check(START_CONTENT.shown_name("gm_valley", "Gm Valley") == "Valley", "an untitled map drops its engine prefix")
	_check(START_CONTENT.shown_name("gm_boreas", "Boreas") == "Boreas" and START_CONTENT.shown_name("gm", "Gm") == "Gm", "a written title stays")

	ProjectSettings.set_setting(GSGameMapPacks.PACKS_SETTING, PackedStringArray(["gamemann/demo-maps"]))
	_check(GSGameMapPacks.install(self) == null, "and none without a content client")
	var cloud := Cloud.new()
	add_child(cloud)
	GSRegistry.register(&"gs_cloud_client", cloud)

	var host := GSGameMapPacks.install(self)
	_check(host != null and GSRegistry.get_service(&"gs_solo") == host, "registered as gs_solo")
	if host == null:
		_finish()
		return
	host.latest_fn = func(id: String) -> String: return "" if id == "gamemann/nuke" else "1.0.0"
	host.set_answer(GSGameMapPacks.ANSWER_NO)
	var given: Array = []
	var late := [0]
	GSGameMapPacks.follow(func(dir: String) -> void: given.append(dir), "maps", func() -> void: late[0] += 1)
	await get_tree().process_frame
	await get_tree().process_frame

	_check(host.available_maps().size() == 2, "the maps the manifest lists, without props or bad ids: %d" % host.available.size())
	_check(cloud.ensured.is_empty() and given.is_empty(), "listing downloads nothing")

	var got: GSResult = await host.fetch_map(&"dust")
	_check(got.ok and cloud.ensured == PackedStringArray(["gamemann/dust"]), "a map with its own pack fetches only that")
	_check(given.size() == 1, "follow() gets the new folder: %d" % given.size())
	_check(late[0] == 1, "and is told it arrived late")
	got = await host.fetch_map(&"nuke")
	_check(got.ok and cloud.ensured[-1] == "gamemann/demo-maps", "else the bulk pack")
	got = await host.fetch_map(&"nope")
	_check(not got.ok, "an unlisted map fails")
	var added: int = await host.download_all()
	_check(added == 0 and given.size() == 2, "nothing is mounted or given twice")

	await _menu(cloud, host)

	host.free()
	_check(GSRegistry.get_service(&"gs_solo") == null, "leaving unregisters")
	var again := GSGameMapPacks.install(self)
	again.latest_fn = func(_id: String) -> String: return "1.0.0"
	again.set_answer(GSGameMapPacks.ANSWER_NO)
	var mounted_when_listed: Array = []
	var _linked := again.maps_changed.connect(func() -> void: mounted_when_listed.append(again.map_roots.size() if again.listed else -1))
	await get_tree().process_frame
	await get_tree().process_frame
	_check(again.map_roots.size() == 2, "what was downloaded mounts again on the next start: %d" % again.map_roots.size())
	_check(mounted_when_listed == [0, 2], "and the list does not wait for that: %s" % [mounted_when_listed])
	again.free()
	await _question(cloud)
	await _hosted(cloud)
	_finish()


## A hosted solo is two processes. The server's must mount what the game's downloaded, or its map list is the build's
## alone: the owner's chooser offered one practice map.
func _hosted(cloud: Cloud) -> void:
	var server := Server.new()
	add_child(server)
	cloud.ensured.clear()
	await server._mount_maps()
	var child := GSRegistry.get_service(&"gs_solo") as GSGameMapPacks
	_check(child != null and child.follower and child.map_roots.size() == 2, "the server mounts what is on disk before its world is built")
	if child == null:
		return
	_check(not child.listed and child.available.is_empty(), "without listing or downloading anything itself")
	var mounts := FileAccess.get_file_as_string(GSGameMapPacks.server_mounts_path()).split("\n")
	_check(mounts.size() == 2, "and says what it mounted: %s" % str(mounts))
	var cfg := ConfigFile.new()
	cfg.load(GSGameMapPacks.prefs_path)
	var game: String = child.display_name if child.display_name != "" else "game"
	var kept: PackedStringArray = cfg.get_value("kept", game, PackedStringArray())
	kept.append("gamemann/later@2.0.0")
	cfg.set_value("kept", game, kept)
	cfg.save(GSGameMapPacks.prefs_path)
	_check(await child.wait_server_mounted("gamemann/later@2.0.0", 10.0), "a pack downloaded during the match is mounted too")
	server.free()
	_check(GSRegistry.get_service(&"gs_solo") == null, "the server takes its host with it")

	GSGameSimHost.prepare_headless = true
	var sim := GSGameSimHost.new()
	add_child(sim)
	await sim._prepare_maps()
	GSGameSimHost.prepare_headless = false
	var parent := GSRegistry.get_service(&"gs_solo") as GSGameMapPacks
	_check(parent != null and not parent.follower and parent.settled and parent.map_roots.size() == 3,
		"the game's process mounts before it starts the server")
	_check(parent != null and parent.defer_question and parent.get_parent() == get_tree().root,
		"and keeps the host for the client to adopt and ask with")
	sim.free()
	if parent != null:
		parent.free()

	var source := FileAccess.get_file_as_string("res://addons/gs_game/runtime/gs_game_map_packs.gd")
	_check(source.contains("client.offline or client.local_link"), "a hosted client, which is linked, still gets the map host")
	for file in ["net/gs_game_sim_host", "net/gs_game_sim_server"]:
		var script := load("res://addons/gs_game/%s.gd" % file) as GDScript
		_check(script != null and script.can_instantiate(), "%s.gd parses" % file)


## The download question and "Download all" in play: the question never sits on a picked map's progress, and the bar is up
## for as long as "Download all" runs.
func _question(cloud: Cloud) -> void:
	GSPaths.remove_tree(ROOT)
	DirAccess.make_dir_recursive_absolute(ROOT)
	var bar := GSBusyIndicator.new()
	var gate := OpenGate.new()
	add_child(gate)
	add_child(bar)
	bar.bind_gate(gate)
	var host := GSGameMapPacks.install(self, gate)
	host.latest_fn = func(id: String) -> String: return "" if id == "gamemann/nuke" else "1.0.0"
	host._show_pick(true, &"dust")
	await _frames(GSGameMapPacks.ASK_AFTER_FRAMES * 2)
	_check(host.settled and not host.asking, "nobody is asked while a picked map downloads")
	host._show_pick(false)
	await _frames(GSGameMapPacks.ASK_AFTER_FRAMES * 2)
	_check(not host.asking, "nor in the map change right after it")
	_check(await _asked(host), "but once it is over")
	host._show_pick(true, &"dust")
	await _frames(2)
	_check(not host.asking and host.find_children("*", "ConfirmationDialog", true, false).is_empty(), "a pick takes an open question down")
	_check(host.answer() == "", "without answering it")
	host._show_pick(false)
	_check(await _asked(host), "and it is put again afterwards")
	cloud.bar_up.clear()
	cloud.slow = true
	host._answered.emit(GSGameMapPacks.ANSWER_YES)
	await _frames(3)
	_check(host.answer() == GSGameMapPacks.ANSWER_YES and host._busy, "yes downloads them all")
	_check(bar.is_showing(), "with the progress bar up in play")
	var _got: GSResult = await host.fetch_map(&"dust")
	_check(bar.is_showing() and bar.blocks_play, "a single map that ends first leaves it up")
	cloud.slow = false
	await _frames(3)
	_check(not host._busy and not bar.is_showing() and not bar.blocks_play, "and it goes when they are in")
	cloud.bar_up.clear()
	var _none: int = await host.download_all()
	_check(cloud.bar_up == [false], "maps that are all here show none: %s" % str(cloud.bar_up))
	host.free()
	host = GSGameMapPacks.install(self, gate)
	host.latest_fn = func(_id: String) -> String: return "1.0.0"
	host.set_answer("")
	await _frames(GSGameMapPacks.ASK_AFTER_FRAMES * 3)
	_check(host.settled and host._all_held() and not host.asking, "and nobody is asked to download what is all here")
	host.set_answer(GSGameMapPacks.ANSWER_YES)
	host.free()
	bar.free()
	gate.free()


func _asked(host: GSGameMapPacks) -> bool:
	var until := Time.get_ticks_msec() + 15000
	while not host.asking and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	return host.asking


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


class OpenGate extends Node:
	func is_open() -> bool:
		return true


class Server extends GSGameSimServer:
	func _ready() -> void:
		pass


## The M menu's list and pick: dust is in the game's own list, nuke is only the pack's.
func _menu(cloud: Cloud, host: GSGameMapPacks) -> void:
	var own: Array = [{"id": "dust", "name": "Dust"}]
	var changed: Array = []
	var said: Array = []
	var rows := func() -> Array: return own
	var listed: Array = GSGameMapPacks.menu_rows(rows).call()
	_check(listed.size() == 2 and str(listed[1]["id"]) == "nuke" and own.size() == 1, "the menu adds the maps not on disk: %s" % str(listed))
	var change := GSGameMapPacks.menu_change(rows, func(id: StringName) -> GSResult:
		changed.append(id)
		return GSResult.success(id), func(text: String) -> void: said.append(text))
	var bar := GSBusyIndicator.new()
	var gate := OpenGate.new()
	add_child(gate)
	add_child(bar)
	bar.bind_gate(gate)
	bar.begin(&"background", "Downloading content")
	_check(not bar.is_showing(), "a background download stays off the screen in play")
	var before := cloud.ensured.size()
	var got: GSResult = await change.call(&"dust")
	_check(got.ok and cloud.ensured.size() == before and said.is_empty(), "a map on disk changes with no download")
	got = await change.call(&"nuke")
	_check(got.ok and cloud.ensured.size() == before + 1 and said.size() == 1, "one that is not downloads first")
	_check(cloud.bar_up[-1], "with the progress bar up in play")
	_check(not bar.blocks_play and not bar.is_showing(), "which goes when it is done")
	_check(changed == [&"dust", &"nuke"], "and then changes: %s" % str(changed))
	got = await change.call(&"nope")
	_check(not got.ok and changed.size() == 2, "a failed download changes nothing")
	_check(not bar.blocks_play and not bar.is_showing(), "and leaves no bar behind")
	var two := GSGameMapPacks.menu_change(rows, func(_id: StringName, _mode: StringName) -> GSResult: return GSResult.success(null))
	_check(two.get_argument_count() == 2, "a change that takes a mode still does")
	var hosted := GSGameMapPacks.menu_change(rows, func(id: StringName) -> GSResult:
		changed.append(id)
		return GSResult.success(id), Callable(), true)
	var waiting := [0, false, false]
	var _later := get_tree().create_timer(1.5).timeout.connect(func() -> void:
		waiting[0] = changed.size()
		waiting[1] = true
		waiting[2] = bar.is_showing()
		var file := FileAccess.open(GSGameMapPacks.server_mounts_path(), FileAccess.WRITE)
		var _stored := file.store_string("\n".join(host.map_keys)))
	got = await hosted.call(&"nuke")
	_check(got.ok and waiting[1] and waiting[0] == 2 and changed.size() == 3, "a hosted change waits for the server to mount the download")
	_check(waiting[2] and not bar.is_showing(), "with the bar up until the server has it")
	host._show_pick(true, &"nuke")
	host._show_pick(true, &"dust")
	host._show_pick(false)
	_check(bar.is_showing(), "two picks: the first to end leaves the bar up")
	host._show_pick(false)
	_check(not bar.is_showing() and not bar.blocks_play, "the last one takes it down")
	bar.queue_free()
	gate.queue_free()
	var _removed := DirAccess.remove_absolute(GSGameMapPacks.server_mounts_path())
	for file in ["gs_game_client_menu", "gs_game_client"]:
		var script := load("res://addons/gs_game/runtime/%s.gd" % file) as GDScript
		_check(script != null and script.can_instantiate(), "%s.gd parses" % file)
	_check(host.on_demand, "listing for the menu means nobody is asked to download all")


func _finish() -> void:
	GSPaths.remove_tree(ROOT)
	ProjectSettings.set_setting(GSGameMapPacks.PACKS_SETTING, null)
	print("gs-game map packs: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)

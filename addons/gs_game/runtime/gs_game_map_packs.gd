class_name GSGameMapPacks
extends Node
## Map packs for a game no shell runs (a native build, a run from the project): it lists every map the game's packs
## publish, downloads them through GameSpice Cloud and mounts them. It registers as [constant SERVICE] with the same
## members the client shell's solo session has, so a game wired for the shell works unchanged; under a shell that
## already registered one, this is never made. A game names its packs in [constant PACKS_SETTING]; see [method follow].
## A player is asked once whether to download them all (a game that downloads each map when picked is not asked), and
## the menu's Maps page lists every map with a button.
## A hosted solo session has two processes and both need the maps: the game's own host lists and downloads them, and the
## server process's [member follower] host mounts what that one recorded.

signal maps_changed()
## The answer to keep, or "" when a pick put the question off.
signal _answered(answer: String)
signal _ask_released()

const CHANNEL := "game.map_packs"
const SERVICE := &"gs_solo"
const CLOUD_SERVICE := &"gs_cloud_client"
const PROGRESS_STAGE := &"map_packs"
## The source a picked map holds on [GSBusyIndicator] until it can be played.
const PICK_SOURCE := &"map_pick"
## The source "Download all" holds there until every pack is in.
const ALL_SOURCE := &"map_all"
## `PackedStringArray` of `<owner>/<maps repo>`: what the shell's `client/solo.json` lists for this game.
const PACKS_SETTING := "gamespice/maps/packs"
const PAGE_ID := &"map_packs"
const ANSWER_YES := "yes"
const ANSWER_NO := "no"
## Frames of an open gate before the question, so it is not under the loading cover.
const ASK_AFTER_FRAMES := 30
## Seconds after a picked map is ready before the question: the map change that follows has its own cover.
const ASK_AFTER_PICK_SEC := 5.0
const ID_PATTERN := "^[a-z0-9][a-z0-9_-]{0,63}$"
## Seconds between a follower's looks for newly downloaded packs.
const FOLLOW_SEC := 1.0
## The most seconds a server waits for its maps, and a map change for the server to mount one.
const MOUNT_WAIT_SEC := 90.0

## Test seam: where the answer and the downloaded pack keys are kept.
static var prefs_path := "user://gs_map_packs.cfg"

var packs: PackedStringArray = PackedStringArray()
var map_roots: PackedStringArray = PackedStringArray()
var map_keys: PackedStringArray = PackedStringArray()
## Every map the packs list, mounted or not: `{id, name, map_kind, pack, key}`.
var available: Array = []
## True once every declared pack has answered or failed.
var listed := false
## The packs whose maps could not be read the last time they were listed.
var unlisted := PackedStringArray()
## Set by [method available_maps]: the game downloads each map when it is picked, so nobody is asked.
var on_demand := false
var start_map: StringName = &""
var display_name := ""
## True while the question is on screen; the client keeps the pointer free for it.
var asking := false
## A sim server's host: mounts what the game's process downloaded; never lists, downloads more, asks or records.
var follower := false
## Set while no client is there to ask the player (the game is still starting its server).
var defer_question := false:
	set(value):
		defer_question = value
		if not value:
			_ask_released.emit()
## True once what an earlier run downloaded, and the start map, have been mounted.
var settled := false
var _unmountable: Dictionary = {}

## The load gate to wait for before asking; may be null.
var gate: Object = null
## Test seam: replaces the `latest.json` lookup: `func(id: String) -> String`, "" for not published.
var latest_fn: Callable = Callable()

var _busy := false
var _latest: Dictionary = {}
## What holds the bottom-right bar up in play: a [GSBusyIndicator] source to how many downloads hold it.
var _held: Dictionary[StringName, int] = {}
var _pick_ended_msec := -1


## Names the background step on whatever shows [GSLoadProgress] (the start menu's bar).
func _report(what: String, done: int, total: int) -> void:
	GSLoadProgress.set_label(PROGRESS_STAGE, what)
	GSLoadProgress.report(PROGRESS_STAGE, done, total)


## Holds the bar for a map the player picked, and puts the download question off until it is over: the question would sit on
## the progress card. Every call with true needs one with false.
func _show_pick(on: bool, id: StringName = &"") -> void:
	_hold_bar(PICK_SOURCE, on, "Getting %s ready" % id)
	if not on:
		_pick_ended_msec = Time.get_ticks_msec()
	elif asking:
		_answered.emit("")


## Keeps the bottom-right bar up in play while [param source] downloads something the player asked for: the bar hides
## background downloads there. Holds are counted, so a download inside another leaves it up.
func _hold_bar(source: StringName, on: bool, text: String = "") -> void:
	var count := maxi(int(_held.get(source, 0)) + (1 if on else -1), 0)
	if count > 0:
		_held[source] = count
	else:
		_held.erase(source)
	var bar := GSBusyIndicator.current()
	if bar == null:
		return
	bar.blocks_play = not _held.is_empty()
	if on:
		bar.begin(source, text)
	elif count == 0:
		bar.end(source)


## The packs the project declares.
static func declared_packs() -> PackedStringArray:
	var out := PackedStringArray()
	var value: Variant = ProjectSettings.get_setting(PACKS_SETTING, PackedStringArray())
	if value is PackedStringArray or value is Array:
		for one: Variant in value:
			if str(one).strip_edges() != "":
				out.append(str(one).strip_edges())
	return out


## A host under [param parent], registered, when the project declares packs and nothing else serves maps. Else null.
static func install(parent: Node, load_gate: Object = null, as_follower := false) -> GSGameMapPacks:
	var declared := declared_packs()
	if declared.is_empty() or GSRegistry.get_service(SERVICE) != null or GSRegistry.get_service(CLOUD_SERVICE) == null:
		return null
	var host := GSGameMapPacks.new()
	host.name = "MapPacks"
	host.packs = declared
	host.gate = load_gate
	host.follower = as_follower
	host.display_name = str(ProjectSettings.get_setting("application/config/name", ""))
	host.start_map = _cmdline_start_map()
	parent.add_child(host)
	GSRegistry.register(SERVICE, host)
	host._begin.call_deferred()
	return host


## The client's two installs, returning the standalone content client or null. Headless is a test run: a cold cache would
## hold the cover on a real download. A game with packs gets the content client online too: a server's map downloads on joining.
## [param client] is a GSGameClient, left untyped: naming it here closes a type cycle that costs every game about 11 MB.
static func wire(client: Node) -> Node:
	if not client.use_standalone_content or DisplayServer.get_name() == "headless":
		return null
	var solo: bool = client.offline or client.own_host
	if not solo and declared_packs().is_empty():
		return null
	var standalone: Node = GSGameStandaloneContent.install(client, client.gate)
	# A hosted solo's client is linked to its own server process, and it is still the only one that can ask and download.
	if client.offline or client.local_link:
		client.map_packs = install(client, client.gate)
		if client.map_packs == null:
			var held := GSRegistry.get_service(SERVICE) as GSGameMapPacks
			if held != null:
				held.gate = client.gate
				held.defer_question = false
				client.map_packs = held
	return standalone


## Waits until what is on disk is mounted, at most [param seconds]; false when it is still not.
func wait_mounted(seconds: float = MOUNT_WAIT_SEC) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not settled and is_inside_tree() and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	return settled


## Where a follower writes what it has mounted, for the game's process to wait on.
static func server_mounts_path() -> String:
	return prefs_path + ".server"


## Waits until the server process has mounted [param key], at most [param seconds].
func wait_server_mounted(key: String, seconds: float = MOUNT_WAIT_SEC) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while is_inside_tree():
		if FileAccess.get_file_as_string(server_mounts_path()).split("\n").has(key):
			return true
		if Time.get_ticks_msec() >= until:
			return false
		await get_tree().create_timer(FOLLOW_SEC, true, false, true).timeout
	return false


## The connected map menu of a hosted solo: [member GSMenuMaps.server_rows_fn] adds the pack maps the server does not
## have yet, [member GSMenuMaps.before_ask_fn] downloads a picked one and waits for the server to mount it.
static func wire_hosted_menu(maps: Object, say: Callable = Callable()) -> void:
	if maps == null or not (&"server_rows_fn" in maps and &"before_ask_fn" in maps):
		return
	var served := {}
	var add_rows := func(rows: Array) -> Array:
		served.clear()
		for row: Dictionary in rows:
			served[str(row.get("id", ""))] = true
		var all: Array = menu_rows(func() -> Array: return rows).call()
		var host: Object = GSRegistry.get_service(SERVICE)
		if host == null or not host.has_method(&"has_map"):
			return all
		# On disk and still not offered is the server's own choice: a map this mode cannot play.
		return all.filter(func(row: Dictionary) -> bool: return served.has(str(row.get("id", ""))) or not bool(host.call(&"has_map", str(row.get("id", "")))))
	var fetch := func(id: StringName) -> GSResult:
		if served.has(String(id)):
			return GSResult.success(id)
		var host := GSRegistry.get_service(SERVICE) as GSGameMapPacks
		if host == null:
			return GSResult.success(id)
		if say.is_valid():
			say.call("Downloading %s…" % id)
		host._show_pick(true, id)
		var got: GSResult = await host.fetch_map(id)
		var served_now: bool = got.ok and await host.wait_server_mounted(str(got.value))
		host._show_pick(false)
		if not got.ok:
			return got
		if not served_now:
			return GSResult.fail(GSError.CODE_STATE, "The server has not loaded %s yet. Try again." % id, str(got.value))
		return GSResult.success(id)
	maps.set(&"server_rows_fn", add_rows)
	maps.set(&"before_ask_fn", fetch)


## Calls [param add] with `<pack>/<subdir>` of every mounted map pack that has it, now and as more are mounted. Each
## folder is given once. [param on_more] is called after folders that arrive later, once the game has built its world:
## reload the rotation there, and lay out a map if none could be. Works the same under the shell's solo session. Does nothing with no host.
static func follow(add: Callable, subdir: String, on_more: Callable = Callable()) -> void:
	var host: Object = GSRegistry.get_service(SERVICE)
	if host == null or not host.has_method(&"map_dirs"):
		return
	var given := {}
	var offer := func(late: bool) -> void:
		if not is_instance_valid(host) or not add.is_valid():
			return
		var before := given.size()
		for dir: String in host.call(&"map_dirs", subdir):
			if not given.has(dir):
				given[dir] = true
				add.call(dir)
		if late and given.size() > before and on_more.is_valid():
			on_more.call()
	offer.call(false)
	if host.has_signal(&"maps_changed"):
		host.connect(&"maps_changed", offer.bind(true))


## The map menu's solo list: [param rows]'s maps, then each map a pack lists that is not on disk. Looked up on each
## opening, so it serves the shell's session too, and asking it for its list means the download question is never put.
static func menu_rows(rows: Callable) -> Callable:
	return func() -> Array:
		var out: Array = (rows.call() as Array).duplicate()
		var host: Object = GSRegistry.get_service(SERVICE)
		if host == null or not host.has_method(&"available_maps") or not host.has_method(&"fetch_map"):
			return out
		var have := {}
		for row: Dictionary in out:
			have[str(row.get("id", ""))] = true
		for row: Dictionary in host.call(&"available_maps"):
			var id := str(row.get("id", ""))
			if id != "" and not have.has(id):
				have[id] = true
				out.append({"id": id, "name": str(row.get("name", id)), "detail": "Download"})
		return out


## The map menu's solo change: a map [param rows] does not have yet is downloaded first, then [param change] runs as
## for any other. [param say] is told what is being downloaded. With [param server_mounts] the change runs in a hosted
## solo's server process, which is given time to mount the download first.
static func menu_change(rows: Callable, change: Callable, say: Callable = Callable(), server_mounts := false) -> Callable:
	var two := change.get_argument_count() >= 2
	var fetch := func(id: StringName) -> GSResult:
		if (rows.call() as Array).any(func(row: Dictionary) -> bool: return str(row.get("id", "")) == String(id)):
			return GSResult.success(id)
		var host: Object = GSRegistry.get_service(SERVICE)
		if host == null or not host.has_method(&"fetch_map"):
			return GSResult.success(id)  # Not ours to fetch: the game's own change says why it cannot.
		if say.is_valid():
			say.call("Downloading %s…" % id)
		var packs := host as GSGameMapPacks
		if packs != null:
			packs._show_pick(true, id)
		var got: GSResult = await host.call(&"fetch_map", id)
		var late: bool = got.ok and server_mounts and packs != null and not await packs.wait_server_mounted(str(got.value))
		if packs != null:
			packs._show_pick(false)
		if late:
			return GSResult.fail(GSError.CODE_STATE, "The server has not loaded %s yet. Try again." % id, str(got.value))
		return got
	if two:
		return func(id: StringName, mode: StringName = &"") -> GSResult:
			var got: GSResult = await fetch.call(id)
			return await change.call(id, mode) if got.ok else got
	return func(id: StringName) -> GSResult:
		var got: GSResult = await fetch.call(id)
		return await change.call(id) if got.ok else got


## `<owner>/<map>`, the one-map pack that stands in for [param bulk] ("" when that is no pack id).
static func per_map_key(bulk: String, map: String) -> String:
	if not valid_id(map) or not bulk.contains("/"):
		return ""
	return "%s/%s" % [bulk.get_slice("/", 0), map]


static func valid_id(id: String) -> bool:
	return RegEx.create_from_string(ID_PATTERN).search(id) != null


## The `kind: map` entries of a manifest's `provides`, as [member available] rows.
static func provided_maps(provides: Dictionary, pack: String) -> Array:
	var out: Array = []
	var entries: Variant = provides.get("entries", [])
	if not (entries is Array):
		return out
	for e: Variant in entries:
		if not (e is Dictionary) or str((e as Dictionary).get("kind", "")) != "map":
			continue
		var id := str((e as Dictionary).get("id", ""))
		if valid_id(id):
			out.append({"id": id, "name": str(e.get("name", id)), "map_kind": str(e.get("map_kind", "")),
				"pack": pack, "key": per_map_key(pack, id)})
	return out


func _exit_tree() -> void:
	for source: StringName in _held.keys():
		_held[source] = 1
		_hold_bar(source, false)
	GSRegistry.unregister_instance(SERVICE, self)


func map_dirs(subdir: String) -> PackedStringArray:
	var out := PackedStringArray()
	for root in map_roots:
		var dir := root.path_join(subdir) if subdir != "" else root
		if DirAccess.dir_exists_absolute(dir):
			out.append(dir)
	return out


func available_maps() -> Array:
	on_demand = true
	return available.duplicate(true)


## Whether [param id] is on disk and mounted: its own pack, or on desktop the whole pack that lists it.
func has_map(id: String) -> bool:
	if _has_map(id):
		return true
	for row: Dictionary in available:
		if str(row.get("id", "")) == id:
			for key in map_keys:
				var pack := key.get_slice("@", 0)
				if pack == str(row["key"]) or (pack == str(row["pack"]) and not GSPlatform.is_web()):
					return true
	return false


## Downloads and mounts one map, with the progress bar up: its own pack when one is published, else the pack that lists it.
func fetch_map(id: StringName) -> GSResult:
	if follower:
		return await _fetch(id)
	_show_pick(true, id)
	var got: GSResult = await _fetch(id)
	_show_pick(false)
	return got


func _fetch(id: StringName) -> GSResult:
	var row: Dictionary = {}
	for one: Dictionary in available:
		if str(one.get("id", "")) == String(id):
			row = one
	if row.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "No map pack lists that map.", String(id))
	var got := GSResult.fail(GSError.CODE_STATE, "Nothing was downloaded.", String(id))
	if str(row["key"]) != "" and await latest_version(str(row["key"])) != "":
		got = await _ensure(str(row["key"]), PackedStringArray(["*"]))
	if not got.ok:
		got = await _ensure(str(row["pack"]), _groups(String(id)))
	if not got.ok:
		GSLog.error(CHANNEL, "a map could not be downloaded", {"map": String(id), "why": str(got.error)})
		return GSResult.fail(GSError.CODE_NETWORK, "Could not download the map %s." % str(row.get("name", id)), str(got.error))
	maps_changed.emit()
	return got


## Downloads and mounts every declared pack, with the progress bar up in play while one is missing; returns how many were
## new. A second call while one runs does nothing.
func download_all() -> int:
	if _busy:
		return 0
	_busy = true
	var added := 0
	for i in packs.size():
		_report("Downloading maps", i, packs.size())
		var pack := packs[i]
		if not _held.has(ALL_SOURCE) and not map_keys.has("%s@%s" % [pack, await latest_version(pack)]):
			_hold_bar(ALL_SOURCE, true, "Downloading maps")
		var before := map_keys.size()
		var got: GSResult = await _ensure(pack, _groups(String(start_map)))
		if not got.ok:
			GSLog.warn(CHANNEL, "a map pack could not be fetched", {"pack": pack, "why": str(got.error)})
		added += map_keys.size() - before
	GSLoadProgress.finish(PROGRESS_STAGE)
	_hold_bar(ALL_SOURCE, false)
	_busy = false
	if added > 0:
		maps_changed.emit()
	return added


## Whether every declared pack is mounted at its newest version, so a "Download all" has nothing to fetch: off the web one picked map
## brings its whole pack. On web a held pack may hold only some of its maps.
func _all_held() -> bool:
	if GSPlatform.is_web():
		return false
	for pack in packs:
		if not map_keys.has("%s@%s" % [pack, _latest.get(pack, "")]):
			return false
	return true


## The version `<id>/latest.json` names (following `moved_to` once), or "" when unknown.
func latest_version(id: String) -> String:
	if _latest.has(id):
		return _latest[id]
	var version := ""
	if latest_fn.is_valid():
		version = str(await latest_fn.call(id))
	else:
		var doc: Dictionary = await _pointer(id)
		var moved := str(doc.get("moved_to", ""))
		if moved != "" and moved.split("/").size() == 2:
			doc = await _pointer(moved)
		version = str(doc.get("version", "")).strip_edges()
	if version.contains("/") or version.contains(".."):
		version = ""
	if version != "":
		_latest[id] = version
	return version


## Adds the Maps page to [param menu] when this addon's host serves maps (a shell's session adds its own).
static func add_page(menu: Object) -> void:
	var host := GSRegistry.get_service(SERVICE) as GSGameMapPacks
	if host != null:
		host.add_to_menu(menu)


## Adds the menu's Maps page to [param menu] (a GSMenu, taken by shape).
func add_to_menu(menu: Object) -> void:
	if menu == null or not menu.has_method(&"add_page"):
		return
	var page_script := GSGameStandaloneContent.script_of("GSMenuPage")
	if page_script == null:
		return
	var page: Object = page_script.call(&"make", PAGE_ID, "Maps", "Download this game's maps.")
	page.set(&"build", func(_kit: Object, body: VBoxContainer) -> void: _build_page(body))
	menu.call(&"add_page", page)


static func _cmdline_start_map() -> StringName:
	var args := OS.get_cmdline_user_args()
	for i in args.size():
		var value := ""
		if args[i] == "--solo-map" and i + 1 < args.size():
			value = args[i + 1]
		elif args[i].begins_with("--solo-map="):
			value = args[i].get_slice("=", 1)
		if valid_id(value):
			return StringName(value)
	return &""


func _cloud() -> Object:
	return GSRegistry.get_service(CLOUD_SERVICE)


func _groups(map: String) -> PackedStringArray:
	if not GSPlatform.is_web():
		return PackedStringArray(["*"])
	return PackedStringArray([map]) if valid_id(map) else PackedStringArray()


func _pointer(id: String) -> Dictionary:
	var cloud := _cloud()
	if cloud == null or not cloud.has_method(&"resolved_http_base_urls"):
		return {}
	var http := GSHttp.new()
	add_child(http)
	var out := {}
	for base: String in cloud.call(&"resolved_http_base_urls"):
		var got: GSResult = await http.get_json("%s/%s/latest.json" % [base.rstrip("/"), id])
		if got.ok and got.value is Dictionary:
			out = got.value
			break
	http.queue_free()
	return out


func _manifest(id: String, version: String) -> GSResult:
	var cloud := _cloud()
	if cloud == null:
		return GSResult.fail(GSError.CODE_STATE, "No content client.", id)
	# The trust file is read in start(); verifying before it says no key is trusted.
	if cloud.has_method(&"start") and not bool(cloud.get(&"_started")):
		var started: GSResult = await cloud.call(&"start")
		if not started.ok:
			return started
	return await cloud.call(&"resolve_manifest", StringName(id), version)


## Mounts [param id] at its latest version and records it.
func _ensure(id: String, groups: PackedStringArray) -> GSResult:
	var cloud := _cloud()
	var version := await latest_version(id)
	if cloud == null or version == "":
		return GSResult.fail(GSError.CODE_NETWORK, "No published version could be read.", id)
	var got: GSResult = await cloud.call(&"ensure", StringName(id), version, groups)
	if not got.ok:
		return got
	_add(id, version)
	return GSResult.success("%s@%s" % [id, version])


func _add(id: String, version: String) -> void:
	var key := "%s@%s" % [id, version]
	if map_keys.has(key):
		return
	map_keys.append(key)
	var cloud := _cloud()
	map_roots.append(GSGameContent.mounted_root(str(cloud.call(&"mount_prefix_for", StringName(id), version))))
	if follower:
		return
	var cfg := _prefs()
	var kept: PackedStringArray = cfg.get_value("kept", _game(), PackedStringArray())
	for old in kept.duplicate():
		if old.begins_with(id + "@"):
			kept.remove_at(kept.find(old))
	kept.append(key)
	cfg.set_value("kept", _game(), kept)
	cfg.save(prefs_path)


func _game() -> String:
	return display_name if display_name != "" else "game"


func _prefs() -> ConfigFile:
	var cfg := ConfigFile.new()
	cfg.load(prefs_path)  # A missing file is the first run.
	return cfg


func answer() -> String:
	return str(_prefs().get_value("answer", _game(), ""))


func set_answer(value: String) -> void:
	var cfg := _prefs()
	cfg.set_value("answer", _game(), value)
	cfg.save(prefs_path)


## Lists every map, mounts what an earlier run downloaded, then downloads them all if the player said so.
## Listed first: remounting many packs takes a minute, and the map picker waits for the list.
func _begin() -> void:
	if follower:
		await _follow()
		return
	var kept: PackedStringArray = _prefs().get_value("kept", _game(), PackedStringArray())
	for key in kept:
		var id := key.get_slice("@", 0)
		# The newest version when the origin answers; what is on disk when it does not.
		if await latest_version(id) == "":
			_latest[id] = key.get_slice("@", 1)
	await _list()
	for i in kept.size():
		_report("Loading downloaded maps", i, kept.size())
		var key := kept[i]
		var id := key.get_slice("@", 0)
		var groups := _groups(String(start_map))
		var got: GSResult = await _ensure(id, groups)
		if not got.ok:
			GSLog.warn(CHANNEL, "a downloaded map pack could not be mounted", {"pack": key, "why": str(got.error)})
	GSLoadProgress.finish(PROGRESS_STAGE)
	if not map_keys.is_empty():
		maps_changed.emit()
	if start_map != &"" and not _has_map(String(start_map)):
		var _got: GSResult = await fetch_map(start_map)
	settled = true
	if defer_question:
		await _ask_released
	if answer() == ANSWER_NO or available.is_empty():
		return
	if answer() == "":
		var said := ""
		while said == "":
			if not await _wait_uncovered() or on_demand or _busy or _all_held():
				return
			said = await _ask()
		set_answer(said)
		if said == ANSWER_NO:
			return
	elif not await _wait_uncovered():
		return  # Not under the cover: a download there would hold it.
	var _added := await download_all()


func _follow() -> void:
	while is_inside_tree():
		await _mount_kept()
		settled = true
		await get_tree().create_timer(FOLLOW_SEC, true, false, true).timeout


## Mounts each recorded pack at exactly the recorded version, then says what is mounted.
func _mount_kept() -> void:
	var kept: PackedStringArray = _prefs().get_value("kept", _game(), PackedStringArray())
	var added := 0
	for key in kept:
		if map_keys.has(key) or _unmountable.has(key):
			continue
		var id := key.get_slice("@", 0)
		_latest[id] = key.get_slice("@", 1)
		var got: GSResult = await _ensure(id, _groups(String(start_map)))
		if got.ok:
			added += 1
		else:
			_unmountable[key] = true
			GSLog.warn(CHANNEL, "the server could not mount a downloaded map pack", {"pack": key, "why": str(got.error)})
	if added > 0:
		GSLog.info(CHANNEL, "the server mounted downloaded maps", {"packs": added, "total": map_keys.size()})
		maps_changed.emit()
	if added > 0 or not settled:
		var file := FileAccess.open(server_mounts_path(), FileAccess.WRITE)
		if file != null:
			var _stored := file.store_string("\n".join(map_keys))


func _has_map(id: String) -> bool:
	for root in map_roots:
		if DirAccess.dir_exists_absolute(root.path_join("maps").path_join(id)) or FileAccess.file_exists(root.path_join("maps").path_join(id + ".json")):
			return true
	return false


func _list() -> void:
	var rows: Array = []
	unlisted.clear()
	for pack in packs:
		var version := await latest_version(pack)
		if version == "":
			GSLog.warn(CHANNEL, "a map pack's newest version could not be read", {"pack": pack})
			unlisted.append(pack)
			continue
		var resolved: GSResult = await _manifest(pack, version)
		if not resolved.ok:
			GSLog.warn(CHANNEL, "a map pack's manifest could not be read", {"pack": pack, "why": str(resolved.error)})
			unlisted.append(pack)
			continue
		rows.append_array(provided_maps(resolved.value.get(&"provides"), pack))
	available = rows
	listed = true
	GSLog.info(CHANNEL, "maps listed", {"maps": rows.size(), "packs": ", ".join(packs)})
	maps_changed.emit()


## Waits until the game is on screen and no picked map is on its way; false when this left the tree.
func _wait_uncovered() -> bool:
	var frames := 0
	while is_inside_tree() and frames < ASK_AFTER_FRAMES:
		await get_tree().process_frame
		var covered: bool = gate != null and is_instance_valid(gate) and not bool(gate.call(&"is_open"))
		var picking := _held.has(PICK_SOURCE) or (_pick_ended_msec >= 0 and Time.get_ticks_msec() - _pick_ended_msec < int(ASK_AFTER_PICK_SEC * 1000.0))
		frames = 0 if covered or picking else frames + 1
	return is_inside_tree()


## The answer, or "" when a picked map took the question down.
func _ask() -> String:
	var dialog := ConfirmationDialog.new()
	dialog.title = "More maps"
	dialog.dialog_text = "Download all %d maps for %s? They download in the background while you play. You can change this later in the menu, under Maps." % [available.size(), _game()]
	dialog.ok_button_text = "Yes, download"
	dialog.cancel_button_text = "Not now"
	dialog.confirmed.connect(func() -> void: _answered.emit(ANSWER_YES))
	dialog.canceled.connect(func() -> void: _answered.emit(ANSWER_NO))
	add_child(dialog)
	var mode := Input.mouse_mode
	asking = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	dialog.popup_centered()
	var said: String = await _answered
	asking = false
	Input.mouse_mode = mode
	dialog.hide()
	dialog.queue_free()
	return said


func _build_page(body: VBoxContainer) -> void:
	var cloud := _cloud()
	if cloud != null and cloud.has_method(&"storage_notice") and str(cloud.call(&"storage_notice")) != "":
		var notice := Label.new()
		notice.text = str(cloud.call(&"storage_notice"))
		notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		body.add_child(notice)
	var all := Button.new()
	all.text = "Download all maps"
	all.disabled = _busy
	all.pressed.connect(func() -> void:
		set_answer(ANSWER_YES)
		all.disabled = true
		var _added := await download_all())
	body.add_child(all)
	if available.is_empty():
		var none := Label.new()
		none.text = "The map list has not loaded."
		body.add_child(none)
	for row: Dictionary in available:
		var button := Button.new()
		var id := StringName(str(row["id"]))
		var have := _has_map(String(id)) or Array(map_keys).any(func(key: String) -> bool: return key.begins_with(str(row["pack"]) + "@"))
		button.text = "%s (downloaded)" % row["name"] if have else "Download %s" % row["name"]
		button.disabled = have
		button.pressed.connect(func() -> void:
			button.disabled = true
			button.text = "Downloading %s…" % row["name"]
			var got: GSResult = await fetch_map(id)
			if is_instance_valid(button):
				button.disabled = got.ok
				button.text = "%s (downloaded)" % row["name"] if got.ok else "Retry %s" % row["name"])
		body.add_child(button)

extends Node
## The content side of a native game's start menu: every map its packs and collections publish, a preview of each, and
## the download of the one picked. Added under the tree's root by the start menu and kept while the game runs, so the
## game that loads next finds the content client and the `gs_solo` host with the picked map already mounted, exactly as
## it does under the client shell. Found by path and used by shape, so gs-menu does not depend on this addon.

const CHANNEL := "game.start_content"
const NODE_NAME := "GSStartContent"
## `PackedStringArray` of `<owner>/<collection>`: maps that are one pack each, which the game itself fetches when picked.
const COLLECTIONS_SETTING := "gamespice/maps/collections"
## The map name prefixes that say what kind of course it is.
const KIND_PREFIXES: PackedStringArray = ["surf", "bhop", "kz"]
## Prefixes that say nothing to a player, dropped from a name nobody wrote: `gm_valley` reads "Valley".
const PLAIN_PREFIXES: PackedStringArray = ["gm", "rp"]
const COLLECTION_FORMAT := 1
const PREVIEW_DIR := "previews"
## Pictures the game itself carries, by map id: its own maps, and pack maps whose pack holds none.
const OWN_PREVIEWS := "res://game/map_previews"
const PREVIEW_TYPES: PackedStringArray = ["webp", "jpg", "png"]

## The list or a map's state changed.
signal maps_changed
## What a download is doing: 0..1 (-1 for unknown) and words for it.
signal progress(fraction: float, text: String)

var packs: Node = null
var cloud: Node = null
var _collection_rows: Array = []
var _pictures := {}
var _manifests := {}
var _listing := true
var _failed := false


## The one under [param tree]'s root, made if missing. Null where nothing can be downloaded (no gs-cloud in the build).
static func install(tree: SceneTree) -> Node:
	var held := tree.root.get_node_or_null(NODE_NAME)
	if held != null:
		return held
	var made: Node = (load("res://addons/gs_game/runtime/gs_game_start_content.gd") as GDScript).new()
	made.name = NODE_NAME
	tree.root.add_child(made)  # Not from a scene's own `_ready`: the root is busy then.
	if made.get(&"cloud") == null:
		made.queue_free()
		return null
	return made


func _ready() -> void:
	cloud = GSGameStandaloneContent.install(self)
	if cloud == null:
		return
	cloud.set_meta(GSGameStandaloneContent.META_ADOPT, true)
	if cloud.has_signal(&"progress_changed"):
		cloud.connect(&"progress_changed", _on_progress)
	packs = GSGameMapPacks.install(self)
	if packs != null:
		var _rows: Array = packs.call(&"available_maps")  # Says this caller downloads on demand, so nobody is asked.
		packs.connect(&"maps_changed", func() -> void: maps_changed.emit())
	_list_collections.call_deferred()


## True until every collection and pack has answered or failed.
func is_listing() -> bool:
	return _listing or (packs != null and not bool(packs.get(&"listed")))


## What the menu says under its maps: still looking, or that some could not be listed. "" when all are there.
func note() -> String:
	# The player's download folder could not be used (gs-cloud's storage_notice).
	if cloud != null and cloud.has_method(&"storage_notice") and str(cloud.call(&"storage_notice")) != "":
		return str(cloud.call(&"storage_notice"))
	if is_listing():
		return "Looking for more maps to download..."
	if _failed or (packs != null and not (packs.get(&"unlisted") as PackedStringArray).is_empty()):
		return "Could not load the full map list. Maps to download may be missing."
	return ""


## Waits until the published maps are known, at most [param seconds].
func wait_listed(seconds: float = 30.0) -> void:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	while is_listing() and Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.1).timeout


## Whether games here find the solo map host. Off while this process is a client of a server: that match's maps are the server's.
func set_solo(on: bool) -> void:
	if packs == null:
		return
	var held := GSRegistry.get_service(GSGameMapPacks.SERVICE) == packs
	if on and not held:
		GSRegistry.register(GSGameMapPacks.SERVICE, packs)
	elif not on and held:
		GSRegistry.unregister_instance(GSGameMapPacks.SERVICE, packs)


## Every published map: `{id, name, detail, map_kind, pack, downloaded, delivery}`. `delivery` is `pack` (mounted before
## the match starts) or `game` (the game downloads it on its own loading screen).
func rows() -> Array:
	var out: Array = []
	if packs != null:
		for row: Dictionary in packs.call(&"available_maps"):
			var one := row.duplicate()
			one["name"] = shown_name(str(row["id"]), str(row.get("name", "")))
			one["downloaded"] = bool(packs.call(&"has_map", str(row["id"])))
			one["delivery"] = "pack"
			out.append(one)
	out.append_array(_collection_rows)
	return out


## The name a card shows for a pack's map: its own title, or a readable one where the title is only the id in capitals.
static func shown_name(id: String, title: String) -> String:
	var kind := id.get_slice("_", 0)
	if title != id.capitalize() or kind not in PLAIN_PREFIXES or id.length() <= kind.length() + 1:
		return title
	return id.trim_prefix(kind + "_").capitalize()


## Makes [param id] ready to start on: downloads and mounts it when a pack holds it, and names it the solo start map.
func prepare(id: String) -> GSResult:
	if packs == null:
		return GSResult.success(id)
	if id != "" and not bool(packs.call(&"has_map", id)):
		for row: Dictionary in packs.call(&"available_maps"):
			if str(row["id"]) == id:
				progress.emit(-1.0, "Downloading %s" % row.get("name", id))
				var got: GSResult = await packs.call(&"fetch_map", StringName(id))
				if not got.ok:
					return got
	packs.set(&"start_map", StringName(id))
	return GSResult.success(id)


## The picture for [param row]: the game's own copy, else the one its published pack carries, else null. Only the picture is downloaded.
func picture(row: Dictionary) -> Texture2D:
	var id := str(row.get("id", ""))
	if _pictures.has(id):
		return _pictures[id]
	var got := held_picture(OWN_PREVIEWS, id)
	for pack: String in [str(row.get("pack", "")), str(row.get("key", ""))]:
		if got != null:
			break
		if pack == "" or packs == null and row.get("delivery") != "game":
			continue
		var manifest: Object = await _manifest(pack)
		if manifest == null:
			continue
		for type in PREVIEW_TYPES:
			var path := "%s/%s.%s" % [PREVIEW_DIR, id, type]
			if not _holds(manifest, path):
				continue
			var bytes: GSResult = await cloud.call(&"read_pack_file", manifest, path)
			if bytes.ok and bytes.value is PackedByteArray:
				got = decode(bytes.value, type)
	_pictures[id] = got
	return got


## The picture of map [param id] in a folder of this build, or null: an imported one, or a raw file (import type "keep").
static func held_picture(dir: String, id: String) -> Texture2D:
	if id == "" or id.contains("/") or id.contains(".."):
		return null
	for type in PREVIEW_TYPES:
		var path := "%s/%s.%s" % [dir, id, type]
		# The file first: ResourceLoader.exists() is also true for a "keep" file, which then does not load.
		if FileAccess.file_exists(path):
			return decode(FileAccess.get_file_as_bytes(path), type)
		if ResourceLoader.exists(path):
			return load(path) as Texture2D
	return null


static func _holds(manifest: Object, path: String) -> bool:
	for file: Object in manifest.get(&"files"):
		if str(file.get(&"path")) == path:
			return true
	return false


static func decode(bytes: PackedByteArray, type: String) -> Texture2D:
	var image := Image.new()
	var err := ERR_INVALID_DATA
	match type:
		"webp": err = image.load_webp_from_buffer(bytes)
		"jpg": err = image.load_jpg_from_buffer(bytes)
		"png": err = image.load_png_from_buffer(bytes)
	return ImageTexture.create_from_image(image) if err == OK and not image.is_empty() else null


func _manifest(pack: String) -> Object:
	if _manifests.has(pack):
		return _manifests[pack]
	var version := await _latest(pack)
	var found: Object = null
	if version != "":
		if not bool(cloud.get(&"_started")):
			var started: GSResult = await cloud.call(&"start")
			if not started.ok:
				return null
		var got: GSResult = await cloud.call(&"resolve_manifest", StringName(pack), version)
		if got.ok:
			found = got.value
	_manifests[pack] = found
	return found


func _latest(pack: String) -> String:
	if packs != null:
		return str(await packs.call(&"latest_version", pack))
	var doc := await _get_json("%s/latest.json" % pack)
	var version := str(doc.get("version", "")).strip_edges()
	return "" if version.contains("/") or version.contains("..") else version


func _get_json(path: String) -> Dictionary:
	var http := GSHttp.new()
	add_child(http)
	var out := {}
	for base: String in cloud.call(&"resolved_http_base_urls"):
		var got: GSResult = await http.get_json("%s/%s" % [base.rstrip("/"), path])
		if got.ok and got.value is Dictionary:
			out = got.value
			break
	http.queue_free()
	return out


func _list_collections() -> void:
	for collection: String in ProjectSettings.get_setting(COLLECTIONS_SETTING, PackedStringArray()):
		var ids := collection_ids(await _get_json("%s/collection.json" % collection), collection)
		if ids.is_empty():
			GSLog.warn(CHANNEL, "a map collection could not be read", {"collection": collection})
			_failed = true
		for id in ids:
			_collection_rows.append(collection_row(collection, id))
	_listing = false
	maps_changed.emit()


## The menu's row for a collection map, whose pack is all that is known of it: `surf_mesa` reads "Mesa", under Surf.
static func collection_row(collection: String, id: String) -> Dictionary:
	var row := {"id": id, "name": id.capitalize(), "map_kind": "", "downloaded": false, "delivery": "game",
		"pack": "%s/%s" % [collection.get_slice("/", 0), id]}
	var kind := id.get_slice("_", 0)
	if kind in KIND_PREFIXES and id.contains("_"):
		row["name"] = id.trim_prefix(kind + "_").capitalize()
		row["group"] = "KZ" if kind == "kz" else kind.capitalize()
	return row


## The map ids of a `collection.json` body `{format, id, version, packs: ["<owner>/<map>"]}`, its own owner's only.
static func collection_ids(doc: Dictionary, collection: String) -> PackedStringArray:
	var out := PackedStringArray()
	var format := int(doc.get("format", 0)) if doc.get("format") is float or doc.get("format") is int else 0
	if format < 1 or format > COLLECTION_FORMAT or not (doc.get("packs") is Array):
		return out
	for pack: Variant in doc["packs"]:
		var parts := str(pack).split("/")
		if parts.size() == 2 and parts[0] == collection.get_slice("/", 0) and GSGameMapPacks.valid_id(parts[1]) and not out.has(parts[1]):
			out.append(parts[1])
	return out


func _on_progress(p: Dictionary) -> void:
	var fraction := float(p.get("fraction", 0.0))
	progress.emit(fraction, "Downloading the map: %d%%" % int(fraction * 100.0))

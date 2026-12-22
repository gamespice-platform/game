class_name GSGameAvatarActionSupport
extends RefCounted
## Row building and optional-addon script loading for [GSGameAvatarActionClient], kept out of its file so none of it counts as per-frame code.

static var _loaded: Dictionary = {}
static var _cache: RefCounted = null


## Groups [param entries] by action kind for the actions reader, keeping urls [param current] has.
static func input_rows(entries: Array, current: Object, url_fn: Callable, flags: Dictionary) -> Dictionary:
	var rows := {}
	for e: Dictionary in entries:
		var kind := String(GSGameAvatarLoadoutMessage.KINDS[clampi(int(e["kind"]), 0, GSGameAvatarLoadoutMessage.KINDS.size() - 1)]).to_upper()
		if not rows.has(kind):
			rows[kind] = []
		if String(e.get("clip", "")) == "":
			(rows[kind] as Array).append({"builtin": e["id"]})
			continue
		var url := ""
		if current.has_method(&"equipped"):
			for kept: Dictionary in current.call(&"equipped", StringName(kind.to_lower())):
				if kept.get("id") == e["id"]:
					url = String(kept.get("url", ""))
		if (url == "" or url == "/") and url_fn.is_valid():
			url = String(url_fn.call(String(e["id"])))
		if url == "":
			url = "/"
			flags["placeholder"] = true
		(rows[kind] as Array).append({"contentId": e["id"], "clip": e["clip"], "loop": e["loop"], "fileUrl": url})
	return rows


## Milliseconds before a wearable whose fetch failed is asked for again.
const WEAR_REFETCH_MS := 60000


## The library rows of the [param ids] whose file is kept; each other one is fetched, at most once a minute.
static func wear_rows(ids: PackedStringArray, wearable_row_fn: Callable, tried: Dictionary, fetch: Callable) -> Array:
	var rows := []
	var now := Time.get_ticks_msec()
	for id in ids:
		var row: Dictionary = wearable_row_fn.call(id) if wearable_row_fn.is_valid() else {}
		if not row.is_empty() and _is_kept(row):
			rows.append(row)
		elif not tried.has(id) or now - int(tried[id]) > WEAR_REFETCH_MS:
			tried[id] = now
			var _f := fetch.call({"id": id})
	return rows


## Whether any of [param ids] is still on its way.
static func any_fetching(ids: PackedStringArray, fetching: Dictionary) -> bool:
	for id in ids:
		if fetching.has(id):
			return true
	return false


static func _is_kept(row: Dictionary) -> bool:
	var cache := _content_cache()
	return cache == null or bool(cache.call(&"has", row))


static func _content_cache() -> RefCounted:
	if _cache == null:
		var kept := script("res://addons/gs_user_avatar/actions/gs_avatar_content_cache.gd")
		if kept != null:
			_cache = kept.new()
	return _cache


static func new_wearer() -> RefCounted:
	var script := script("res://addons/gs_user_avatar/wearables/gs_avatar_wearables.gd")
	if script == null:
		return null
	var wearer: RefCounted = script.new()
	wearer.set(&"cache", _content_cache())
	return wearer


## A script by path, loaded once; null when the optional addon is absent.
static func script(path: String) -> GDScript:
	if not _loaded.has(path):
		_loaded[path] = load(path) as GDScript if ResourceLoader.exists(path) else null
	return _loaded[path]

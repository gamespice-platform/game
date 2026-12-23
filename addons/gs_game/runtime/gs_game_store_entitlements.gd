class_name GSGameStoreEntitlements
extends RefCounted

## Adds what the site store says a player owns to a GameSpice Loadout manager's entitlements, with no per-game code.
## GameSpice Loadout is optional and reached through the global class list; without it (or a `gs_backbone_client`) nothing changes.

const CHANNEL := "game.store"
## Loaded when asked, not preloaded: it names GSGameModule, which leads back here.
const POINTS_PATH := "res://addons/gs_game/runtime/gs_game_points.gd"
## Holds the manager's site source, for the read ahead on a seat.
const META := &"gs_game_store_entitlements"
## Holds the `func(storage_key: String) -> String` that names the player to the site; "" is a guest or a bot, who own nothing there.
const KEY_META := &"gs_game_store_site_key"

static var _scripts: Dictionary = {}


## Wraps `manager.entitlement_source` so the player's site entitlements are merged in. False when already wrapped or not a loadout manager.
## The site knows a player only by the key the backbone issued, and a game stores loadouts under its own (`pg-player-00000003`):
## [param site_key_fn] turns one into the other, and is taken on by a manager that is already wrapped. Without it the storage key is sent.
static func attach(manager: Object, site_key_fn: Callable = Callable()) -> bool:
	if manager == null or not "entitlement_source" in manager:
		return false
	if site_key_fn.is_valid():
		manager.set_meta(KEY_META, site_key_fn)
	if manager.has_meta(META):
		return false
	var site_script: Script = _class_script("GSLoadoutSiteSource")
	var ents_script: Script = _class_script("GSLoadoutEntitlements")
	if site_script == null or ents_script == null:
		return false
	if "store_url" in manager and str(manager.get("store_url")) == "":
		manager.set("store_url", GSGameStorePanel.default_store_url())
	var site: Object = site_script.new()
	manager.set_meta(META, site)
	var weak := weakref(manager)
	var inner: Callable = manager.get("entitlement_source")
	manager.set("entitlement_source", func(key: String) -> Object:
		var base: Variant = inner.call(key) if inner.is_valid() else null
		var out: Object = ents_script.call("of", base if base is Array else [])
		if base is Object:
			out.call("merge", base)
		var player := _site_key(weak.get_ref(), key)
		if player != "" and _read(site, player):
			out.call("merge", ents_script.call("of", site.call("ids_of", player)))
		return out)
	GSLog.debug(CHANNEL, "site store entitlements attached", {"manager": str(manager.get_path()) if manager is Node and manager.is_inside_tree() else ""})
	return true


## Reads what [param site_key] owns ahead of the first spawn, which would otherwise drop a bought item from the loadout.
static func read_ahead(manager: Object, site_key: String) -> bool:
	if manager == null or site_key == "" or not manager.has_meta(META):
		return false
	return _read(manager.get_meta(META), site_key)


static func _read(site: Object, site_key: String) -> bool:
	if site.get("client") == null:
		site.set("client", GSRegistry.get_service(&"gs_backbone_client"))
	if site.get("client") == null:
		return false
	site.call("source", site_key)
	return true


static func _site_key(manager: Object, storage_key: String) -> String:
	var fn: Variant = manager.get_meta(KEY_META) if manager != null and manager.has_meta(KEY_META) else null
	return str((fn as Callable).call(storage_key)) if fn is Callable and (fn as Callable).is_valid() else storage_key


## The key the backbone issued the player on [param session], or "" for a guest and a bot.
static func issued_key(session: GSClientSession) -> String:
	if not _scripts.has(POINTS_PATH):
		_scripts[POINTS_PATH] = load(POINTS_PATH)
	return str((_scripts[POINTS_PATH] as Script).call("key_of", session))


## The site's key for the player who stores loadouts under [param storage_key], among the seated [param sessions]: their issued key, the
## key [param feed_key_fn] gives them, or a game's own key ending in the userid (`hungry-00000003`, `ph-hunter-u3`). "" for a guest or
## a bot; a key that names nobody seated comes back unchanged.
static func site_key_among(storage_key: String, sessions: Array, feed_key_fn: Callable = Callable()) -> String:
	for s: GSClientSession in sessions:
		if storage_key != "" and issued_key(s) == storage_key:
			return storage_key
	for s: GSClientSession in sessions:
		if feed_key_fn.is_valid() and str(feed_key_fn.call(s)) == storage_key:
			return issued_key(s)
	var tail := storage_key.get_slice("-", storage_key.get_slice_count("-") - 1)
	var digits := tail.trim_prefix("u") if tail.begins_with("u") else (tail if tail.length() == 8 else "")
	if tail == storage_key or digits == "" or not digits.is_valid_int():
		return storage_key
	for s: GSClientSession in sessions:
		if s.userid == digits.to_int():
			return issued_key(s)
	return storage_key


## Gives a GameSpice Menu loadout menu locked store items on the solo path: [param command_fn] returns the game's GameSpice Loadout command (null before the match exists), [param key_fn] the player's storage key. Connected needs nothing more, the menu already asks `/loadout locked`. Returns false for a menu without the hooks.
static func wire_menu(menu: Object, command_fn: Callable, key_fn: Callable) -> bool:
	if menu == null or not "offer_fn" in menu or not "store_fn" in menu:
		return false
	# Weak: the menu holds these callables, so capturing it would be a RefCounted cycle that leaks at exit.
	var weak := weakref(menu)
	menu.set("offer_fn", func() -> Variant:
		var command: Object = command_fn.call()
		var key := str(key_fn.call())
		if command == null or key == "":
			return GSResult.fail(GSError.CODE_STATE, "Join the match first.")
		attach(command.get("manager"))
		var live: Object = weak.get_ref()
		return await command.call("offer", key, live == null or bool(live.get("include_locked"))))
	menu.set("store_fn", func(item_id: StringName) -> String:
		var command: Object = command_fn.call()
		var manager: Object = command.get("manager") if command != null else null
		if manager != null and manager.has_method("request_store"):
			return str(manager.call("request_store", item_id))
		return GSGameStorePanel.default_store_url())
	return true


## Attaches to every loadout manager under `root`, and reads ahead for [param seated_key], the site key of a player who just sat down. Harmless twice.
static func attach_tree(root: Node, site_key_fn: Callable = Callable(), seated_key: String = "") -> int:
	var n := 0
	for node: Node in root.find_children("*", "", true, false):
		if not ("entitlement_source" in node and node.has_method("entitlements_for")):
			continue
		if attach(node, site_key_fn):
			n += 1
		read_ahead(node, seated_key)
	return n


static func _class_script(class_id: String) -> Script:
	if _scripts.has(class_id):
		return _scripts[class_id]
	var found: Script = null
	for c: Dictionary in ProjectSettings.get_global_class_list():
		if str(c.get("class", "")) == class_id:
			found = load(str(c.get("path", ""))) as Script
			break
	_scripts[class_id] = found
	return found

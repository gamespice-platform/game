extends RefCounted

## What the workbench's Players and Match pages read from a game that gives no [code]players_fn[/code] or
## [code]maps_fn[/code]. The match is found from where the workbench hangs (or the netcode it serves): the first node,
## walking up, whose [code]game[/code] or [code]world[/code] (or itself) is a match. Everything here is duck-typed:
##
## Players: [code]workbench_players() -> Array[/code] of rows, else [code]players[/code] (id -> object), else
## [code]drivers[/code], else [code]players()[/code]. A bot has [code]is_bot[/code], or its id is in the
## [code]bot_ids()[/code] of the match, the host node or the host's [code]bridge[/code].
## Maps: [code]workbench_maps() -> {maps, current}[/code] with [code]workbench_change_map(id: String) -> GSResult[/code],
## else [code]change_map_now[/code] (map_doc), [code]change_course_now[/code] (course_doc), [code]change_house[/code]
## (houses) or [code]set_mountain[/code] (mountain_rows).


## [host, match] from the first of [param starts] that leads to one; [null, null] when none does.
static func find(starts: Array) -> Array:
	for start: Variant in starts:
		var node: Node = start as Node
		while node != null:
			for prop: String in ["game", "world"]:
				var held: Variant = node.get(prop)
				if typeof(held) == TYPE_OBJECT and is_instance_valid(held) and is_match(held):
					return [node, held]
			if is_match(node):
				return [node, node]
			node = node.get_parent()
	return [null, null]


static func is_match(o: Object) -> bool:
	return o.has_method(&"workbench_players") or o.has_method(&"workbench_maps") or o.has_method(&"players") \
		or o.get("players") is Dictionary or o.get("drivers") is Dictionary


## The match's player rows: {id, name, bot, tags}.
static func players(match_: Object, host: Object = null) -> Array:
	if match_ == null:
		return []
	if match_.has_method(&"workbench_players"):
		return match_.call(&"workbench_players")
	var bots := {}
	var holders: Array = [match_, host, host.get("bridge") if host != null else null]
	for holder: Variant in holders:
		if typeof(holder) == TYPE_OBJECT and is_instance_valid(holder) and (holder as Object).has_method(&"bot_ids"):
			for id: Variant in (holder as Object).call(&"bot_ids"):
				bots[str(id)] = true
	var table: Variant = match_.get("players")
	if not table is Dictionary:
		table = match_.get("drivers")
	var out: Array = []
	if table is Dictionary:
		for id: Variant in table:
			_add_row(out, str(id), table[id], bots)
	elif match_.has_method(&"players"):
		for p: Variant in match_.call(&"players"):
			if typeof(p) == TYPE_OBJECT:
				var id: Variant = (p as Object).get("player_id")
				_add_row(out, str(id if id != null else (p as Object).get("id")), p, bots)
	return out


static func _add_row(out: Array, id: String, p: Variant, bots: Dictionary) -> void:
	if typeof(p) != TYPE_OBJECT or not is_instance_valid(p):
		return
	var o: Object = p
	var shown: Variant = o.get("display_name")
	if shown == null and not o is Node:
		shown = o.get("name")
	var flag: Variant = o.get("is_bot")
	var bot := bots.has(id) or (typeof(flag) == TYPE_BOOL and bool(flag))
	out.append({"id": id, "name": str(shown) if shown != null else id, "bot": bot, "tags": ["bot"] if bot else []})


## {maps, current} of the match; both empty when it has none.
static func maps(match_: Object) -> Dictionary:
	var none := {"maps": [], "current": ""}
	if match_ == null:
		return none
	if match_.has_method(&"workbench_maps"):
		return match_.call(&"workbench_maps")
	if match_.has_method(&"change_map_now"):
		return _catalogued(match_, &"playable", "map_ids", "map_doc")
	if match_.has_method(&"change_course_now"):
		return _catalogued(match_, &"playable_courses", "course_ids", "course_doc")
	var houses: Variant = match_.get("houses")
	if match_.has_method(&"change_house") and houses is Dictionary:
		return {"maps": _strings((houses as Dictionary).keys()), "current": str(match_.get("house_id"))}
	if match_.has_method(&"set_mountain") and match_.has_method(&"mountain_rows"):
		var ids: Array = []
		for row: Dictionary in match_.call(&"mountain_rows"):
			ids.append(str(row.get("id", "")))
		return {"maps": ids, "current": str(match_.get("mountain_id"))}
	return none


static func _catalogued(match_: Object, list: StringName, ids: String, doc: String) -> Dictionary:
	var catalogue: Variant = match_.get("catalogue")
	var config: Variant = match_.get("config")
	var open: Variant = match_.get(doc)
	var out: Array = []
	if typeof(catalogue) == TYPE_OBJECT and catalogue != null and catalogue.has_method(list) and config != null:
		out = _strings(catalogue.call(list, config.get(ids)))
	return {"maps": out, "current": str((open as Dictionary).get("id", "")) if open is Dictionary else ""}


static func _strings(values: Array) -> Array:
	var out: Array = []
	for v: Variant in values:
		out.append(str(v))
	return out


## Callable(id: String) -> GSResult that changes the match's map; invalid when it cannot.
static func changer(match_: Object) -> Callable:
	if match_ == null:
		return Callable()
	if match_.has_method(&"workbench_change_map"):
		return Callable(match_, &"workbench_change_map")
	for method: StringName in [&"change_map_now", &"change_course_now", &"change_house", &"set_mountain"]:
		if match_.has_method(method):
			return func(id: String) -> Variant: return match_.call(method, StringName(id))
	return Callable()

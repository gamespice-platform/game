extends RefCounted
## What the start menu chose for the match about to start: the map, the game mode and every option, keyed by cvar name
## (`dr_round_seconds`, `bot_difficulty`). It travels in one environment variable, so the solo game in this process,
## the simulation child some games play solo in, and a hosted server all read the same thing the same way.
## The start menu and the client shell write the variable; they do not depend on this addon, so the name is the contract.
## A game's config takes its keys through [GSGameConfigBinder]; a game reads its map with [method start_map].

const ENV := "GS_START_OPTIONS"
const SERVICE := &"gs_solo"
const ID_PATTERN := "^[a-z0-9][a-z0-9_-]{0,63}$"


## `{map, mode, values}`, or empty when the game was not started from a menu.
static func read() -> Dictionary:
	var text := OS.get_environment(ENV)
	if text == "":
		return {}
	var parsed: Variant = JSON.parse_string(text)
	return parsed if parsed is Dictionary else {}


## The chosen options, by cvar name.
static func values() -> Dictionary:
	var got: Variant = read().get("values", {})
	return got if got is Dictionary else {}


## The chosen value of one cvar, or [param fallback] when the menu did not set it.
static func value(cvar: String, fallback: Variant = null) -> Variant:
	return values().get(cvar, fallback)


## The cvars the player moved off the menu's default, as a set. A map's own pace (`round_seconds` in its document) gives
## way to these and only these: the rest are sent too, but nobody asked for them.
static func changed_keys() -> Dictionary:
	var out := {}
	var keys: Variant = read().get("changed", [])
	for key: Variant in (keys if keys is Array else []):
		out[str(key)] = true
	return out


## Sets the choice for the match about to start (and for any child process it starts).
static func publish(map: String, mode: String, chosen: Dictionary, moved: Array = []) -> void:
	OS.set_environment(ENV, JSON.stringify({"map": map, "mode": mode, "values": chosen, "changed": moved}))


static func clear() -> void:
	OS.unset_environment(ENV)


## The map this match starts on: what the solo host was asked for, else what the menu chose. Empty for the game's own first map.
static func start_map() -> StringName:
	var host: Object = GSRegistry.get_service(SERVICE)
	if host != null and &"start_map" in host:
		var asked := _id(str(host.get(&"start_map")))
		if asked != &"":
			return asked
	return _id(str(read().get("map", "")))


## The game mode the menu chose, or empty.
static func start_mode() -> StringName:
	return _id(str(read().get("mode", "")))


## The part of [param chosen] that belongs to a config whose cvars start with [param prefix], by field name. Only keys
## [param fields] has are taken, so a second config in the same game does not pick up another's option.
static func fields_for(prefix: String, fields: PackedStringArray, chosen: Dictionary) -> Dictionary:
	var out := {}
	for field in fields:
		var cvar := "%s_%s" % [prefix, field] if prefix != "" else field
		if chosen.has(cvar):
			out[field] = chosen[cvar]
	return out


static func _id(text: String) -> StringName:
	return StringName(text) if RegEx.create_from_string(ID_PATTERN).search(text) != null else &""

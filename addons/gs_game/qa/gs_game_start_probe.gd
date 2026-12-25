extends Node
## Whether a game takes what its start menu offers. Reads `game/start.json`, moves every option off its default, starts
## the game the way a native build does, and reads each value back out of the running game. Exits 1 when one was ignored.
##   <scene> [-- --host] [--map ID] [--mode ID] [--patience N] [--look KEY=member.member,...]
## --pack-map ID: start on a published map the way the menu does, downloading it; `any` for the first not here yet.
## --look: where a node of the game holds an option that no console binder owns, such as a rules object.
## Solo by default; `--host` boots the self-hosted server instead. Tool only: no game loads it.

const OPTIONS := preload("../runtime/gs_game_start_options.gd")
const START := "res://game/start.json"
const HOST := "res://addons/gs_menu/launch/gs_native_host.gd"
const BOT_SETTINGS := "res://addons/gs_bot/core/gs_bot_settings.gd"
const CONTENT := preload("../runtime/gs_game_start_content.gd")
const DIR := "user://start_probe"

var _hosting := false
var _map := ""
var _mode := ""
var _mode_held := false
## What the other modes' own options must read while a mode without any is on.
var _left_off := {}
var _wait := 60.0
var _data := {}
var _values := {}
var _bots := -1
var _pending := {}
var _found := {}
var _looks := {}
var _pack_map := ""


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	_hosting = args.has("--host")
	_map = _argument(args, "--map")
	_mode = _argument(args, "--mode")
	_wait = float(_argument(args, "--patience", "60"))
	_pack_map = _argument(args, "--pack-map")
	for look: String in _argument(args, "--look").split(",", false):
		_looks[look.get_slice("=", 0)] = look.get_slice("=", 1)
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(START))
	if not parsed is Dictionary:
		print("not ok start.json does not parse")
		get_tree().quit(2)
		return
	_data = parsed
	_choose()
	# The game becomes the current scene; this node stays beside it.
	get_tree().current_scene = null
	_run.call_deferred()


func _choose() -> void:
	var maps: Array = _data.get("maps", [])
	var modes: Array = _data.get("modes", [])
	var chosen := {}
	for mode: Dictionary in modes:
		var id := str(mode.get("id", ""))
		var here := maps.any(func(row: Dictionary) -> bool: return _hosts(row, id))
		if _mode == id or (_mode == "" and str(mode.get("only", "")) != ("solo" if _hosting else "host") \
				and (not mode.get("needs_map", false) or _pack_map != "" or here)):
			chosen = mode
	_mode = str(chosen.get("id", _mode))
	if _map == "":
		for row: Dictionary in maps:
			if _hosts(row, _mode):
				_map = str(row["id"])
	# A mode that is only a set of options, or that the map decides, is proved by those: no node holds its id.
	var here_modes := modes.filter(func(mode: Dictionary) -> bool: return str(mode.get("only", "")) != ("solo" if _hosting else "host"))
	_mode_held = here_modes.size() > 1 and not chosen.has("set") and not bool(chosen.get("needs_map", false))
	if _mode_held:
		for mode: Dictionary in here_modes:
			for key: String in mode.get("set", {}):
				if mode["set"][key] is bool:
					_left_off[key] = not bool(mode["set"][key])
		_mode_held = _left_off.is_empty()
	for option: Dictionary in _data.get("options", []):
		var only := str(option.get("only", ""))
		var in_modes: Array = option.get("modes", [])
		if only == ("solo" if _hosting else "host") or (not in_modes.is_empty() and not in_modes.has(_mode)):
			continue
		_values[str(option["key"])] = _moved(option)
	_values.merge(chosen.get("set", {}), true)
	if _data.has("bots"):
		_bots = int(_data["bots"]) + 1
		_values["bot_quota"] = _bots


static func _hosts(row: Dictionary, mode: String) -> bool:
	var modes: Array = row.get("modes", [])
	return modes.is_empty() or mode == "" or modes.has(mode)


static func _moved(option: Dictionary) -> Variant:
	var now: Variant = option.get("default")
	match str(option.get("type", "")):
		"bool":
			return not bool(now)
		"choice":
			for choice: Dictionary in option["choices"]:
				if str(choice["value"]) != str(now):
					return choice["value"]
		"int", "float":
			var step := float(option.get("step", 1))
			var up := float(now) + step
			return up if up <= float(option.get("max", INF)) else float(now) - step
	return now


## Lists the published maps, picks one and has it downloaded (a host downloads it itself). False when that failed.
func _get_pack_map() -> bool:
	var content := CONTENT.install(get_tree())
	if content == null:
		print("not ok this build has no content client")
		return false
	await content.call(&"wait_listed")
	var rows: Array = (content.call(&"rows") as Array).filter(func(row: Dictionary) -> bool:
		return row.get("delivery") == "pack" and (str(row["id"]) == _pack_map or (_pack_map == "any" and _of_mode(row))))
	# One that has to be downloaded shows more, but a pack an earlier run left on this machine still has to start.
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return not a["downloaded"] and b["downloaded"])
	if rows.is_empty():
		print("not ok no published map answers to %s" % _pack_map)
		return false
	_map = str(rows[0]["id"])
	print("pack map %s, downloaded before: %s" % [_map, rows[0]["downloaded"]])
	if _hosting:
		return true
	var got: GSResult = await content.call(&"prepare", _map)
	print("%s download %s" % ["ok" if got.ok else "not ok", "done" if got.ok else str(got.error)])
	return got.ok


## Whether a published map's kind is the chosen mode, or no mode of this game's at all.
func _of_mode(row: Dictionary) -> bool:
	var kind := str(row.get("map_kind", ""))
	return kind == _mode or not (_data.get("modes", []) as Array).any(func(mode: Dictionary) -> bool: return str(mode.get("id", "")) == kind)


func _run() -> void:
	if _pack_map != "" and not await _get_pack_map():
		get_tree().quit(1)
		return
	OPTIONS.publish(_map, _mode, _values, _values.keys())
	print("probe %s %s map=%s mode=%s values=%s" % [_data.get("id"), "host" if _hosting else "solo", _map, _mode, _values])
	_values.merge(_left_off)
	for key: String in _values:
		_pending[key] = "never seen"
	if _hosting:
		_pending["max_players"] = "never seen"
		_values["max_players"] = int(_data.get("max_players", 0)) + 1
		_boot_host()
	else:
		var _hooked := get_tree().node_added.connect(_apply_bots)
		var _changed := get_tree().change_scene_to_file(str(ProjectSettings.get_setting("application/run/main_scene")))
	var until := Time.get_ticks_msec() + int(_wait * 1000.0)
	while Time.get_ticks_msec() < until:
		await get_tree().create_timer(0.5, true, false, true).timeout
		_look()
		if _pending.is_empty() and (_map == "" or _found.has("map")) and (not _mode_held or _found.has("mode")):
			break
	_report()


func _boot_host() -> void:
	if not ResourceLoader.exists(HOST):
		_pending["host"] = "gs_menu is not linked"
		return
	var _made := DirAccess.make_dir_recursive_absolute(DIR)
	var path := DIR.path_join("host.json")
	var file := FileAccess.open(path, FileAccess.WRITE)
	var _stored := file.store_string(JSON.stringify({"ready": DIR.path_join("ready"), "port": 26000 + absi(hash(_data.get("id"))) % 4000,
			"server_scene": _data.get("server_scene", ""), "module": _data.get("module", ""), "map": _map, "pack_map": _pack_map != "",
			"max_players": _values["max_players"], "map_command": _data.get("map_command", ""), "values": _values}))
	file.close()
	var host := (load(HOST) as GDScript).new() as Node
	host.name = "Host"
	host.call(&"setup", path)
	get_tree().root.add_child(host)


func _apply_bots(node: Node) -> void:
	if _bots >= 0 and &"offline_bots" in node:
		node.set(&"offline_bots", _bots)


## Ticks off every value some part of the running game now holds.
func _look() -> void:
	var server := get_node_or_null("/root/Host/Server")
	var console := server.get(&"console") as Object if server != null else null
	for node: Node in get_tree().root.find_children("*", "", true, false):
		if is_ancestor_of(node) or node == self:
			continue
		for member: StringName in [&"config_binder", &"_solo_binder", &"binder"]:
			if member in node and is_instance_valid(node.get(member)):
				_look_in(node.get(member), str(node.name))
		if _pending.has("bot_quota") and not _hosting and &"offline_bots" in node and int(node.get(&"offline_bots")) == _bots:
			_take("bot_quota", "%s.offline_bots" % node.name)
		if _pending.has("bot_difficulty") and ResourceLoader.exists(BOT_SETTINGS):
			_look_difficulty(node)
		_look_places(node)
		for key: String in _looks:
			if _pending.has(key):
				_look_member(node, key, str(_looks[key]))
	for script: String in ["res://game/hungry_tuning.gd"]:
		if ResourceLoader.exists(script) and (load(script) as GDScript).get(&"binder") is Object:
			_look_in((load(script) as GDScript).get(&"binder"), "HungryTuning")
	if console == null:
		return
	var room := console.call(&"find_cvar", "sv_maxplayers") as Object
	if _pending.has("max_players") and room != null and _same(room.call(&"get_string"), _values["max_players"]):
		_take("max_players", "sv_maxplayers")
	for key: String in _pending.keys():
		var cvar := console.call(&"find_cvar", key) as Object
		if cvar != null and key in ["bot_quota", "bot_difficulty"] and _same(cvar.call(&"get_string"), _values[key]):
			_take(key, "cvar")
		elif cvar == null and key not in ["host", "max_players"]:
			_pending[key] = "no such cvar on the server"


func _look_in(binder: Object, where: String) -> void:
	var config := binder.get(&"config") as Object
	if config == null:
		return
	var prefix := str(binder.get(&"cvar_prefix"))
	for key: String in _pending.keys():
		var field := key.trim_prefix(prefix + "_") if prefix != "" else key
		if field == key and prefix != "" or not StringName(field) in config:
			continue
		var has: Variant = config.get(StringName(field))
		if _same(has, _values[key]):
			_take(key, "%s.config.%s = %s" % [where, field, has])
		else:
			_pending[key] = "%s.config.%s is %s" % [where, field, has]


func _look_member(node: Node, key: String, path: String) -> void:
	var held: Variant = node
	for member: String in path.split("."):
		if held is Dictionary and (held as Dictionary).has(StringName(member)):
			held = (held as Dictionary)[StringName(member)]
			continue
		if typeof(held) != TYPE_OBJECT or not is_instance_valid(held) or not StringName(member) in held:
			return
		held = (held as Object).get(StringName(member))
	if _same(held, _values[key]):
		_take(key, "%s.%s = %s" % [node.name, path, held])
	else:
		_pending[key] = "%s.%s is %s" % [node.name, path, held]


func _look_difficulty(node: Node) -> void:
	for meta in node.get_meta_list():
		var held: Variant = node.get_meta(meta)
		if not is_instance_valid(held) or not (held as Object).has_method(&"difficulty"):
			continue
		var level := str((held as Object).call(&"difficulty"))
		if level == str(_values["bot_difficulty"]):
			_take("bot_difficulty", "%s %s" % [node.name, meta])
		else:
			_pending["bot_difficulty"] = "%s has %s" % [node.name, level]


func _look_places(node: Node) -> void:
	for wanted: Array in [["map", _map], ["mode", _mode]]:
		for name_: String in places(node, str(wanted[1])):
			if not str(_found.get(wanted[0], "")).contains("%s.%s" % [node.name, name_]):
				_found[wanted[0]] = ("%s %s.%s" % [_found.get(wanted[0], ""), node.name, name_]).strip_edges()


## The members in which a game's node holds `id` as its map or mode, other than the wish to start on it. A map a host has announced is
## still loading, so it is not held yet.
static func places(node: Node, id: String) -> PackedStringArray:
	var found := PackedStringArray()
	if node.get_script() == null or id == "":
		return found
	for property in node.get_property_list():
		if not int(property["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			continue
		var name_ := str(property["name"])
		if name_.contains("start") or name_.contains("next") or name_ == "announced":
			continue
		var held: Variant = node.get(name_)
		if typeof(held) == TYPE_OBJECT:
			if not is_instance_valid(held):
				continue
			if &"current" in held and typeof((held as Object).get(&"current")) == TYPE_OBJECT:
				held = (held as Object).get(&"current")
			if not is_instance_valid(held) or not &"id" in held:
				continue
			held = (held as Object).get(&"id")
		elif held is Dictionary:
			var of_ids := (held as Dictionary).is_typed_key() and (held as Dictionary).get_typed_key_builtin() != TYPE_STRING
			held = null if of_ids else (held as Dictionary).get("id")
		if (held is String or held is StringName) and str(held) == id:
			var _added := found.append(name_)
	return found


func _take(key: String, where: String) -> void:
	var _was := _pending.erase(key)
	print("ok %s = %s (%s)" % [key, _values[key], where])


static func _same(a: Variant, b: Variant) -> bool:
	return str(a) == str(b) or (_number(a) != INF and is_equal_approx(_number(a), _number(b)))


static func _number(v: Variant) -> float:
	if v is bool:
		return 1.0 if v else 0.0
	if v is int or v is float:
		return float(v)
	return str(v).to_float() if str(v).is_valid_float() else INF


## The game's own scripts that do not compile: a game runs on without them, and may still show every option it was given.
static func broken_scripts(folder: String) -> PackedStringArray:
	var out := PackedStringArray()
	for file in ResourceLoader.list_directory(folder):
		var path := folder.path_join(file)
		if file.ends_with("/"):
			out.append_array(broken_scripts(path.trim_suffix("/")))
		# A `.gd.uid` left behind by a deleted script is listed as that script.
		elif file.ends_with(".gd") and ResourceLoader.exists(path) and ResourceLoader.load(path) == null:
			var _added := out.append(path)
	return out


func _report() -> void:
	for path in broken_scripts("res://game"):
		_pending[path] = "does not compile"
	for wanted: Array in [["map", _map], ["mode", _mode]]:
		if str(wanted[1]) == "" or (wanted[0] == "mode" and not _mode_held):
			continue
		if _found.has(wanted[0]):
			print("ok %s = %s (%s)" % [wanted[0], wanted[1], _found[wanted[0]]])
		else:
			_pending[wanted[0]] = "%s is held nowhere" % wanted[1]
	for key: String in _pending:
		print("not ok %s wanted %s, %s" % [key, _values.get(key, ""), _pending[key]])
	print("PROBE %s %s: %d failed" % [_data.get("id"), "host" if _hosting else "solo", _pending.size()])
	get_tree().quit(1 if not _pending.is_empty() else 0)


static func _argument(args: PackedStringArray, key: String, fallback := "") -> String:
	var at := args.find(key)
	return args[at + 1] if at >= 0 and at + 1 < args.size() else fallback

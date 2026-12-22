class_name GSGameAdminActions
extends RefCounted

## The workbench's admin action table: add or remove a bot, kick, ban, change map, restart the round, switch the web interface.
## Each row names the admin flag it needs; [method run] re-checks it on every call, for the panel, a remote admin ([GSGameWorkbenchRemote]
## op "action") and the console. Commands go through [GSConsole] with only the needed flag and no immunity.

const CHANNEL := "game.workbench.actions"
const MAX_ARG := 120

## Row id -> {label, flag, args: Array of arg names, help}. Order is the display order.
const ROWS := [
	{"id": "bot_add", "label": "Add bot", "flag": "cvar", "args": [], "help": "Raise bot_quota by one"},
	{"id": "bot_remove", "label": "Remove bot", "flag": "cvar", "args": [], "help": "Lower bot_quota by one"},
	{"id": "bot_clear", "label": "Remove all bots", "flag": "cvar", "args": [], "help": "Set bot_quota to 0"},
	{"id": "kick", "label": "Kick player", "flag": "kick", "args": ["target", "reason"], "help": "Remove a player from the match"},
	{"id": "ban", "label": "Ban player", "flag": "ban", "args": ["target", "duration", "reason"], "help": "Duration like 30m, 2d; 0 is permanent"},
	{"id": "changemap", "label": "Change map", "flag": "changemap", "args": ["map"], "help": "Load another map now"},
	{"id": "restart_round", "label": "Restart round", "flag": "changemap", "args": [], "help": "Start the round over"},
	{"id": "http_on", "label": "Enable web interface", "flag": "config", "args": [], "help": "Start the workbench HTTP page"},
	{"id": "http_off", "label": "Disable web interface", "flag": "config", "args": [], "help": "Stop the workbench HTTP page"},
]
const BOT_CVAR := "bot_quota"
const BOT_MODE_CVAR := "bot_quota_mode"

var console: GSConsole = null
## Game-supplied behaviour: id -> Callable(args: Dictionary) -> GSResult. "restart_round", "http_on" and "http_off" live here.
## A handler under any other id (bot_add, kick, changemap, ...) wins over the console, which is how a solo game with no [GSServer] console offers the same rows.
var handlers: Dictionary = {}
## id -> Callable() -> bool: true when the row can be used now (default true). A row whose "available" is false is listed as hidden.
var available: Dictionary = {}
## Callable() -> Callable(map: String) -> GSResult: how the match itself changes map (invalid when it cannot). Used for "changemap" when there is no handler and no `map` command.
var changer_fn: Callable = Callable()


func _init(p_console: GSConsole = null) -> void:
	console = p_console


## The rows [param held] ( Callable(flag: String) -> bool) may use: {id, label, flag, args, help, enabled}. Rows the caller lacks the flag for, or the game cannot do, are left out.
func list(held: Callable) -> Array:
	var out: Array = []
	for row: Dictionary in ROWS:
		var id: String = row["id"]
		if not _usable(id):
			continue
		if not bool(held.call(row["flag"])):
			continue
		out.append({"id": id, "label": row["label"], "flag": row["flag"], "args": row["args"], "help": row["help"], "enabled": true})
	return out


func row_of(id: String) -> Dictionary:
	for row: Dictionary in ROWS:
		if row["id"] == id:
			return row
	return {}


## Runs action [param id] with [param args] ({arg name: String}) for a caller whose flags [param held] answers. Value: a short result text.
func run(id: String, args: Dictionary, held: Callable, who: String = "") -> GSResult:
	var row := row_of(id)
	if row.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "unknown action '%s'" % id)
	if not _usable(id):
		return GSResult.fail(GSError.CODE_STATE, "'%s' is not available here" % row["label"])
	if not bool(held.call(row["flag"])):
		GSLog.warn(CHANNEL, "admin action refused", {"action": id, "who": who, "flag": row["flag"]})
		return GSResult.fail(GSError.CODE_FORBIDDEN, "'%s' needs '%s'" % [row["label"], row["flag"]])
	var clean := _clean_args(row, args)
	if not clean.ok:
		return clean
	var made: GSResult = _dispatch(id, clean.value as Dictionary, row)
	GSLog.info(CHANNEL, "admin action", {"action": id, "who": who, "args": str(clean.value), "ok": made.ok})
	return made


## Handlers for bot_add, bot_remove and bot_clear over a game's own bot count: [param count_fn] `Callable() -> int` (bots now), [param set_fn] `Callable(int) -> Variant` (a [GSResult] or nothing). For a solo game with no console.
static func bot_handlers(count_fn: Callable, set_fn: Callable) -> Dictionary:
	var change := func(want: int) -> GSResult:
		var made: Variant = set_fn.call(maxi(want, 0))
		if made is GSResult and not (made as GSResult).ok:
			return made
		return GSResult.success("bots: %d" % maxi(want, 0))
	return {
		"bot_add": func(_a: Dictionary) -> GSResult: return change.call(int(count_fn.call()) + 1),
		"bot_remove": func(_a: Dictionary) -> GSResult: return change.call(int(count_fn.call()) - 1),
		"bot_clear": func(_a: Dictionary) -> GSResult: return change.call(0)}


## [method bot_handlers] over a world that keeps `players` (a Dictionary id -> object with `is_bot`) and has `add_player(id, name)` / `remove_player(id)`, the shape the round-based games share. Stand-ins are keyed `u<first_session + n>`; [param name_fn] `Callable(index: int) -> String` names one.
static func roster_bot_handlers(world: Object, first_session: int, name_fn: Callable) -> Dictionary:
	var bots := func() -> Array:
		var ids: Array = []
		var table: Dictionary = world.get("players")
		for id: Variant in table:
			if bool((table[id] as Object).get("is_bot")):
				ids.append(id)
		return ids
	var count_fn := func() -> int: return (bots.call() as Array).size()
	var set_fn := func(wanted: int) -> void:
		var have: Array = bots.call()
		while have.size() > wanted:
			world.call("remove_player", have.pop_back())
		var next := 0
		while have.size() < wanted:
			var id := StringName("u%d" % (first_session + next))
			next += 1
			if (world.get("players") as Dictionary).has(id):
				continue
			var bot: Object = world.call("add_player", id, str(name_fn.call(have.size())))
			if bot != null:
				bot.set("is_bot", true)
			have.append(id)
	return bot_handlers(count_fn, set_fn)


## The whole solo wiring of a round-based game on [param wb]: [method roster_bot_handlers] as its `solo_handlers`, and a restart that calls `world.start()`. [param wb] is a [GSGameWorkbench]; the game replaces its own copy of this with one call.
static func solo_wiring(wb: Object, world: Object, first_session: int, name_fn: Callable) -> void:
	wb.set("solo_handlers", roster_bot_handlers(world, first_session, name_fn))
	wb.set("solo_players_fn", func() -> Array:
		return preload("res://addons/gs_game/runtime/gs_game_workbench_feed.gd").roster_rows(world))
	wb.set("restart_round_fn", func(_args: Variant) -> GSResult:
		world.call("start")
		return GSResult.success("round restarted"))


func _usable(id: String) -> bool:
	if available.has(id) and not bool((available[id] as Callable).call()):
		return false
	if handlers.has(id):
		return true
	if id == "changemap" and _changer().is_valid():
		return true
	if id.begins_with("bot_"):
		return console != null and console.find_cvar(BOT_CVAR) != null
	if id in ["kick", "ban", "changemap"]:
		return console != null
	return handlers.has(id)


func _dispatch(id: String, args: Dictionary, row: Dictionary) -> GSResult:
	if handlers.has(id):
		return (handlers[id] as Callable).call(args)
	if id == "changemap":
		var change := _changer()
		if change.is_valid():
			var made: Variant = change.call(str(args["map"]))
			if made is GSResult and not (made as GSResult).ok:
				return made
			return GSResult.success("changing to %s" % args["map"])
	match id:
		"bot_add", "bot_remove", "bot_clear":
			return _bots(id)
		"kick":
			return _line("kick %s %s" % [_q(args["target"]), args["reason"]] if not str(args["reason"]).is_empty() else "kick %s" % _q(args["target"]), row)
		"ban":
			return _line("ban %s %s %s" % [_q(args["target"]), args["duration"] if not str(args["duration"]).is_empty() else "0", args["reason"]], row)
		"changemap":
			# `map` changes the map within the game; a server without it changes games.
			return _line("%s %s" % ["map" if console.find_command("map") != null else "changelevel", _q(args["map"])], row)
	return (handlers[id] as Callable).call(args)


func _changer() -> Callable:
	if not changer_fn.is_valid() or (console != null and console.find_command("map") != null):
		return Callable()
	return changer_fn.call()


func _bots(id: String) -> GSResult:
	var quota := console.find_cvar(BOT_CVAR)
	var want := 0
	if id == "bot_add":
		want = quota.get_int() + 1
	elif id == "bot_remove":
		want = maxi(quota.get_int() - 1, 0)
	var res := console.set_cvar(BOT_CVAR, str(want))
	if not res.ok:
		return res
	var mode := console.find_cvar(BOT_MODE_CVAR)
	if want > 0 and mode != null and mode.get_string() == "off":
		var _m := console.set_cvar(BOT_MODE_CVAR, "fixed")
	return GSResult.success("bots: %d" % want)


func _line(line: String, row: Dictionary) -> GSResult:
	var ctx := GSCmdContext.internal(line.get_slice(" ", 0), PackedStringArray())
	ctx.permissions = PackedStringArray([str(row["flag"])])
	ctx.immunity = GSAdminFlags.NO_IMMUNITY
	var replies: Array[String] = []
	ctx.reply_sink = func(text: String) -> void: replies.append(text)
	var res := console.execute(line, ctx)
	if not res.ok:
		return res
	return GSResult.success(" ".join(PackedStringArray(replies)) if not replies.is_empty() else "done")


## Console statements split on ';' and newlines, so those (and quotes) never reach a command line.
func _clean_args(row: Dictionary, args: Dictionary) -> GSResult:
	var out := {}
	for name: String in row["args"]:
		var v := str(args.get(name, "")).strip_edges()
		if v.length() > MAX_ARG:
			return GSResult.fail(GSError.CODE_INVALID, "'%s' is too long" % name)
		for bad in [";", "\n", "\r", "\""]:
			if v.contains(bad):
				return GSResult.fail(GSError.CODE_INVALID, "'%s' has a character that is not allowed" % name)
		out[name] = v
	for name: String in ["target", "map"]:
		if (row["args"] as Array).has(name) and str(out[name]).is_empty():
			return GSResult.fail(GSError.CODE_INVALID, "'%s' is required" % name)
	return GSResult.success(out)


static func _q(v: Variant) -> String:
	var s := str(v)
	return "\"%s\"" % s if s.contains(" ") else s

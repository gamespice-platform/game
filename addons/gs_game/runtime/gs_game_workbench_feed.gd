extends RefCounted
## What the workbench panel's Players and Match pages show, and the refusals it says on screen.
##
## The rows come from whoever owns the match: this process (local panel), or the server over the remote workbench's op
## "feed", which gives only what the asking admin's flags let them act on. One of these lives with one panel.

## UTF-8 bytes of rows in one reply, under [constant GSGameWorkbenchMessage.MAX_TEXT].
const _World := preload("res://addons/gs_game/runtime/gs_game_workbench_world.gd")
const PAGE_BYTES := 7000
const LOCAL_EVERY := 2.0
const REMOTE_EVERY := 5.0

var _panel: Control = null
## The local source, Callable() -> {players, maps, current}; unset on a remote admin's panel.
var _local: Callable = Callable()
var _client: GSGameWorkbenchRemoteClient = null
var _wait := 0.0
var _shown_players: Variant = null
var _shown_maps: Variant = null
## The seq of the feed request in flight (0 none) and the rows of the pages so far.
var _seq := 0
var _players: Array = []
var _maps: Array = []
## Requests whose refusal is nothing to tell the admin: a list or feed, or an action that already reports itself.
var _quiet: Dictionary = {}
## A remote panel's action list request and the actions it has in flight.
var _list_seq := 0
var _pending: Dictionary = {}


static func local(panel: Control, source: Callable) -> RefCounted:
	var f: RefCounted = new()
	f.set("_panel", panel)
	f.set("_local", source)
	f.call("refresh")
	return f


static func remote(panel: Control, client: GSGameWorkbenchRemoteClient) -> RefCounted:
	var f: RefCounted = new()
	f.set("_panel", panel)
	f.set("_client", client)
	client.replied.connect(f._on_replied)
	client.refused.connect(f._on_refused)
	f.call("refresh")
	return f


func detach() -> void:
	if _client != null and _client.replied.is_connected(_on_replied):
		_client.replied.disconnect(_on_replied)
		_client.refused.disconnect(_on_refused)
	_panel = null


## A request the panel made whose refusal it already shows (or never should).
func quiet(seq: int) -> int:
	_quiet[seq] = true
	return seq


## Fills a remote panel's action buttons from the server; what each did is said on the panel.
func actions() -> void:
	if _client != null and _panel != null and is_instance_valid(_panel) and _panel.has_method(&"add_actions"):
		_list_seq = quiet(_client.request({"op": "action", "id": ""}))


func _run_action(id: String, args: Dictionary) -> Variant:
	_pending[quiet(_client.request({"op": "action", "id": id, "args": args}))] = true
	return null


func _on_action_reply(seq: int, reply: Dictionary) -> void:
	var ok := bool(reply.get("ok", false))
	if seq == _list_seq:
		if ok:
			_panel.call(&"add_actions", reply.get("value", []), _run_action)
	elif _pending.erase(seq):
		_panel.call(&"show_action_result", str(reply.get("value", "done")) if ok else str((reply.get("error", {}) as Dictionary).get("message", "refused")), not ok)
		# The rows that depend on state (the web interface switch, bots) are asked for again.
		actions()
		refresh()


## Call while the panel is open.
func tick(delta: float) -> void:
	_wait -= delta
	if _wait <= 0.0:
		refresh()


func refresh() -> void:
	_wait = REMOTE_EVERY if _client != null else LOCAL_EVERY
	if _panel == null or not is_instance_valid(_panel):
		return
	if _client != null:
		if _seq == 0 and _client.allowed:
			_players = []
			_maps = []
			_ask(0)
	elif _local.is_valid():
		var data: Dictionary = _local.call()
		_show(data.get("players", []), data.get("maps", []), str(data.get("current", "")))


func _ask(from: int) -> void:
	_seq = quiet(_client.request({"op": "feed", "from": from}))


func _show(players: Array, maps: Array, current: String) -> void:
	# Only what moved: a redraw would take the admin's selection with it.
	if _panel.has_method(&"set_players") and (_shown_players == null or _shown_players != players):
		_shown_players = players.duplicate(true)
		_panel.call(&"set_players", players)
	var both := [maps, current]
	if _panel.has_method(&"set_maps") and (_shown_maps == null or _shown_maps != both):
		_shown_maps = both.duplicate(true)
		_panel.call(&"set_maps", maps, current)


func _on_replied(seq: int, reply: Dictionary) -> void:
	var ok := bool(reply.get("ok", false))
	# A refusal follows as `refused`, which needs the mark.
	if ok:
		_quiet.erase(seq)
	if _panel == null or not is_instance_valid(_panel):
		return
	if seq != _seq:
		_on_action_reply(seq, reply)
		return
	_seq = 0
	var value: Variant = reply.get("value")
	if not ok or not (value is Dictionary):
		return
	var page_data: Dictionary = value
	_players.append_array(page_data.get("players", []))
	_maps.append_array(page_data.get("maps", []))
	var next := int(page_data.get("next", -1))
	if next >= 0:
		_ask(next)
		return
	_show(_players, _maps, str(page_data.get("current", "")))


func _on_refused(seq: int, message: String) -> void:
	if _quiet.erase(seq):
		return
	if _panel != null and is_instance_valid(_panel) and _panel.has_method(&"show_action_result"):
		_panel.call(&"show_action_result", message, true)


## The match on [param server] (a GSServer, or null in solo) as player rows {id, name, sub, tags, ping, bot}. [param solo]
## is the game's own roster rows: all of them without a server console, only its bots beside a server's sessions.
static func server_players(server: GSServer, solo: Callable) -> Array:
	var out: Array = []
	var hosted := server != null and server.console != null
	if hosted:
		for s: GSClientSession in server.playing_sessions():
			var row := {"id": str(s.userid), "name": s.display_name, "sub": "#%d" % s.userid, "tags": ["admin"] if s.is_admin() else [], "bot": false}
			if s.ping_ms >= 0:
				row["ping"] = s.ping_ms
			out.append(row)
	if solo.is_valid():
		for row: Dictionary in solo.call():
			if not hosted or bool(row.get("bot", false)):
				out.append(row)
	return out


## Callable(id) -> GSResult changing the map of the match found from [param nodes]; invalid when it cannot.
static func changer(nodes: Array) -> Callable:
	return _World.changer(_World.find(nodes)[1])


## {players, maps, current}: the game's functions first, then the server, then the match found from [param nodes].
static func data(server: GSServer, players_fn: Callable, solo_fn: Callable, maps_fn: Callable, nodes: Array) -> Dictionary:
	var found := _World.find(nodes)
	var solo := solo_fn if solo_fn.is_valid() else func() -> Array: return _World.players(found[1], found[0])
	var maps: Dictionary
	if maps_fn.is_valid():
		maps = maps_fn.call()
	else:
		maps = server_maps(server)
		# Without a `map` command the server only lists games: the match's own maps say more.
		if (maps["maps"] as Array).is_empty() or server == null or server.console == null or server.console.find_command("map") == null:
			var own := _World.maps(found[1])
			if not (own["maps"] as Array).is_empty():
				maps = own
	return {"players": players_fn.call() if players_fn.is_valid() else server_players(server, solo),
		"maps": maps.get("maps", []), "current": str(maps.get("current", ""))}


## The maps the server can change to and the one it is on: {maps, current}. The `map` command's completer says; a server
## with no `map` command changes games instead. A `map` command with no completer says nothing (give `maps_fn`).
static func server_maps(server: GSServer) -> Dictionary:
	var maps: Array = []
	var current := ""
	if server != null and server.console != null and server.games != null:
		var cmd := server.console.find_command("map")
		if cmd == null:
			maps.assign(server.games.game_ids())
			current = server.games.current_content_id()
		elif cmd.completer.is_valid():
			maps.assign(cmd.completer.call("", 0))
			current = server.games.current_map()
	return {"maps": maps, "current": current}


## The rows of a world that keeps `players` (id -> object with `display_name` and `is_bot`).
static func roster_rows(world: Object) -> Array:
	return _World.players(world)


## One wire page of [param data] from index [param from] (players first, then maps), holding only what [param held]
## (Callable(flag) -> bool) may act on: all players for kick or ban, bots for cvar, maps for changemap. {players, maps, current, next}.
static func page(data: Dictionary, held: Callable, from: int) -> Dictionary:
	var moderates := bool(held.call("kick")) or bool(held.call("ban"))
	var bots := bool(held.call("cvar"))
	var changes := bool(held.call("changemap"))
	var rows: Array = []
	for row: Dictionary in data.get("players", []):
		if moderates or (bots and bool(row.get("bot", false))):
			rows.append(row)
	var maps: Array = data.get("maps", []) if changes else []
	var out_players: Array = []
	var out_maps: Array = []
	var total := rows.size() + maps.size()
	var used := 0
	var at := maxi(from, 0)
	while at < total:
		var entry: Variant = rows[at] if at < rows.size() else maps[at - rows.size()]
		var cost := JSON.stringify(entry).to_utf8_buffer().size() + 1
		# One entry always goes, or a long one would stall the pages.
		if used + cost > PAGE_BYTES and used > 0:
			break
		used += cost
		if at < rows.size():
			out_players.append(entry)
		else:
			out_maps.append(entry)
		at += 1
	return {"players": out_players, "maps": out_maps, "current": str(data.get("current", "")) if changes else "", "next": at if at < total else -1}

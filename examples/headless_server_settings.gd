extends Node

## Server settings and admin actions in the workbench: every cvar is offered, admin-only ones need root, the web interface is on by default and can be forbidden, actions are flag-gated and sanitised, and a refused toggle key says why.

var _passed := 0
var _failed := 0
var _failures := PackedStringArray()
var console: GSConsole
var acts: GSGameAdminActions
var adm: Callable
var mod: Callable


class FakeApi:
	extends RefCounted
	var calls: Array = []

	func handle(actor: Variant, req: Dictionary) -> GSResult:
		if req.get("op") != "get":
			calls.append([actor, req])
		return GSResult.success({"changed": true})


func _ready() -> void:
	GSLog.print_to_stdout = false
	GSLog.mirror_to_engine = false
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		_failures.append(what)


func _held_of(flags: Array) -> Callable:
	return func(f: String) -> bool: return flags.has(f)


func _run() -> void:
	print("gs-game: server settings and admin actions")
	console = GSConsole.new()
	add_child(console)
	var _a := console.cvar("mp_roundtime", "5", "Round minutes", GSConVar.FLAG_ARCHIVE).with_range(1, 30)
	var _b := console.cvar("mp_friendlyfire", "0", "Friendly fire", GSConVar.FLAG_ARCHIVE).with_range(0, 1)
	var _c := console.cvar("sv_gravity", "9.8", "Gravity", GSConVar.FLAG_ARCHIVE)
	var _d := console.cvar("sv_motd", "hello", "Message", GSConVar.FLAG_ARCHIVE)
	var _e := console.cvar("rcon_password", "", "Secret", GSConVar.FLAG_ARCHIVE)
	var _f := console.cvar("lonely", "1", "Alone", GSConVar.FLAG_ARCHIVE)
	var _g := console.cvar(GSGameAdminActions.BOT_CVAR, "0", "Bots", GSConVar.FLAG_ARCHIVE)
	var _h := console.cvar(GSGameAdminActions.BOT_MODE_CVAR, "off", "Bot mode", GSConVar.FLAG_ARCHIVE)
	var _i := console.cvar("hidden_one", "1", "Hidden", GSConVar.FLAG_HIDDEN)
	_check_types()
	_check_install()
	_check_actions()
	_check_remote()
	await _check_panel()
	_check_solo()
	_check_port()
	_check_toggle_key()

	print("%d passed, %d failed" % [_passed, _failed])
	for f in _failures:
		print("FAIL: " + f)
	get_tree().quit(1 if _failed > 0 else 0)

func _check_types() -> void:
	# Types and tiers.
	_check(GSGameServerSettings.type_of(console.find_cvar("mp_friendlyfire")) == "bool", "0..1 default is a bool")
	_check(GSGameServerSettings.type_of(console.find_cvar("mp_roundtime")) == "int", "an integer default is an int")
	_check(GSGameServerSettings.type_of(console.find_cvar("sv_gravity")) == "float", "a decimal default is a float")
	_check(GSGameServerSettings.type_of(console.find_cvar("sv_motd")) == "string", "text is a string")
	GSGameServerSettings.ensure_cvars(console)
	_check(console.get_bool(GSGameServerSettings.HTTP_CVAR) and console.get_bool(GSGameServerSettings.HTTP_ALLOWED_CVAR), "the web interface is on and allowed by default")
	var plan := GSGameServerSettings.plan(console)
	var admin: Dictionary = (plan[GSGameServerSettings.ADMIN_KIND] as Dictionary)["types"]
	_check(admin.has("rcon_password") and admin.has(GSGameServerSettings.HTTP_CVAR), "secrets and the workbench's own cvars are admin-only")
	var all_names := {}
	for kind: String in plan:
		for n: String in (plan[kind] as Dictionary)["types"]:
			all_names[n] = kind
	_check(all_names.get("mp_roundtime") == "server_mp" and all_names.get("sv_gravity") == "server_sv", "cvars group by prefix")
	_check(all_names.get("lonely") == GSGameServerSettings.MISC_KIND, "a lone prefix lands in misc")
	_check(not all_names.has("hidden_one"), "hidden cvars are not offered")
	_check(all_names.has("sv_motd") and not admin.has("sv_motd"), "an ordinary cvar is a moderator's")

func _check_install() -> void:
	# Install into a workbench.
	var runtime := GSProfileRuntime.new()
	runtime.permit = func(_x: Variant, _f: String) -> bool: return true
	var wb := GSGameWorkbench.new()
	var gated := GSGameServerSettings.install(wb, console, runtime)
	_check(gated.get(GSGameServerSettings.ADMIN_KIND) == "root", "install reports the admin kind's flag")
	for st: Object in wb._sets:
		runtime.add_set(st)
	var req := GSProfileRuntime.make_request("set", "server_mp", "server", "mp_roundtime", 9)
	var r := runtime.handle_request("t", req)
	_check(r.ok and console.get_int("mp_roundtime") == 9, "an edit applies live to the cvar %s" % (r.error.message if not r.ok else ""))
	wb.free()

func _check_actions() -> void:
	# Actions.
	acts = GSGameAdminActions.new(console)
	var calls: Array = []
	acts.handlers["http_on"] = func(_a2: Dictionary) -> GSResult:
		calls.append("on")
		return GSResult.success("on")
	mod = _held_of(["cvar"])
	adm = _held_of(["cvar", "kick", "ban", "changemap", "config", "root"])
	var ids := acts.list(mod).map(func(row: Dictionary) -> String: return row["id"])
	_check(ids == ["bot_add", "bot_remove", "bot_clear"], "a moderator lists only the bot rows, got %s" % str(ids))
	var ids2 := acts.list(adm).map(func(row: Dictionary) -> String: return row["id"])
	_check(ids2.has("kick") and ids2.has("http_on") and not ids2.has("restart_round") and not ids2.has("http_off"), "an admin lists what the game can do, got %s" % str(ids2))
	_check(acts.run("bot_add", {}, mod).ok and console.get_int("bot_quota") == 1, "add bot raises the quota")
	_check(console.get_string("bot_quota_mode") == "fixed", "and turns the mode from off to fixed")
	_check(acts.run("bot_add", {}, mod).ok and console.get_int("bot_quota") == 2, "again")
	_check(acts.run("bot_remove", {}, mod).ok and console.get_int("bot_quota") == 1, "remove bot lowers it")
	_check(acts.run("bot_clear", {}, mod).ok and console.get_int("bot_quota") == 0, "remove all bots zeroes it")
	_check(acts.run("bot_remove", {}, mod).ok and console.get_int("bot_quota") == 0, "quota never goes below zero")
	var denied := acts.run("kick", {"target": "bob"}, mod)
	_check(not denied.ok and denied.code() == GSError.CODE_FORBIDDEN, "a moderator is refused kick")
	_check(acts.run("nope", {}, adm).code() == GSError.CODE_INVALID, "an unknown action is invalid")
	_check(acts.run("restart_round", {}, adm).code() == GSError.CODE_STATE, "restart_round without a game handler is unavailable")
	acts.handlers["restart_round"] = func(_a3: Dictionary) -> GSResult:
		calls.append("restart")
		return GSResult.success("ok")
	_check(acts.run("restart_round", {}, adm).ok and calls.has("restart"), "restart_round runs the game's handler")
	_check(acts.run("http_on", {}, adm).ok and calls.has("on"), "http_on runs its handler")
	acts.available["http_on"] = func() -> bool: return false
	_check(acts.run("http_on", {}, adm).code() == GSError.CODE_STATE, "a forbidden web interface closes its row")
	_check(acts.run("kick", {"target": "bob; quit"}, adm).code() == GSError.CODE_INVALID, "a ';' in an argument is refused")
	_check(acts.run("changemap", {"map": ""}, adm).code() == GSError.CODE_INVALID, "a required argument may not be empty")

func _check_remote() -> void:
	# Remote: default on, kind gating, action op.
	var rc := GSConsole.new()
	add_child(rc)
	GSGameWorkbenchRemote.ensure_cvar(rc)
	_check(rc.get_bool(GSGameWorkbenchRemote.CVAR), "sv_workbench_remote is on by default; flags still gate")
	var net := GSNetManager.new()
	net.is_server = true
	net.local_peer_id = 0
	net.config_file = ""
	var _s := net.setup()
	var remote: GSGameWorkbenchRemote = GSGameWorkbenchRemote.serve(net).value
	var fapi := FakeApi.new()
	remote.api = fapi
	remote.enabled_fn = func() -> bool: return true
	var flags := {"admin": ["cvar", "root", "kick", "changemap", "config"], "mod": ["cvar"]}
	remote.uid_fn = func(p: int) -> String: return "admin" if p == 5 else "mod"
	remote.connected_fn = func(_p: int) -> bool: return true
	remote.permit_uid_fn = func(uid: String, flag: String) -> bool: return (flags.get(uid, []) as Array).has(flag)
	remote.kind_flags = {GSGameServerSettings.ADMIN_KIND: "root"}
	remote.actions = acts
	var set_admin := JSON.stringify({"op": "set", "kind": GSGameServerSettings.ADMIN_KIND, "id": "server", "key": "rcon_password", "value": "x"})
	var set_mp := JSON.stringify({"op": "set", "kind": "server_mp", "id": "server", "key": "mp_roundtime", "value": 3})
	_check(not remote._serve_request(6, set_admin).ok and fapi.calls.is_empty(), "a moderator cannot edit the admin kind")
	_check(remote._serve_request(6, set_mp).ok, "a moderator edits an ordinary server setting")
	_check(remote._serve_request(5, set_admin).ok, "an admin edits the admin kind")
	var listed := remote._serve_request(6, JSON.stringify({"op": "action", "id": ""}))
	_check(listed.ok and (listed.value as Array).size() == 3, "a moderator's action list has the bot rows")
	var bad := remote._serve_request(6, JSON.stringify({"op": "action", "id": "kick", "args": {"target": "bob"}}))
	_check(not bad.ok and bad.code() == GSError.CODE_FORBIDDEN, "a remote moderator's kick is refused")
	var good := remote._serve_request(5, JSON.stringify({"op": "action", "id": "bot_add"}))
	_check(good.ok and rc != null and console.get_int("bot_quota") == 1, "a remote admin's action runs")

func _check_panel() -> void:
	# The panel's actions card.
	var wbs := GSGameWorkbench.new()
	var rapi := GSWorkbenchApi.new(GSProfileRuntime.new())
	var ov: Variant = GSWorkbenchOverlay.create(rapi, "t", {}, false)
	if ov != null:
		add_child(ov as Node)
		var ran: Array = []
		(ov as Object).call("add_actions", acts.list(adm), func(id: String, a: Dictionary) -> Variant:
			ran.append([id, a])
			return GSResult.success("ok"))
		var btns := (ov as Node).find_children("*", "Button", true, false).filter(func(b: Node) -> bool: return (b as Button).text == "Add bot")
		_check(btns.size() == 1, "the panel shows an Add bot button")
		if btns.size() == 1:
			(btns[0] as Button).pressed.emit()
			_check(ran.size() == 1 and ran[0][0] == "bot_add", "pressing it runs the action")
		(ov as Object).call("add_actions", [], Callable())
		await get_tree().process_frame
		btns = (ov as Node).find_children("*", "Button", true, false).filter(func(b: Node) -> bool: return (b as Button).text == "Add bot")
		_check(btns.is_empty(), "no rows removes the card")
		(ov as Node).queue_free()
	wbs.free()

func _check_solo() -> void:
	# Solo: no console, the game's own handlers give the same rows and run.
	var bots := {"n": 2}
	var solo := GSGameAdminActions.new(null)
	solo.handlers = GSGameAdminActions.bot_handlers(func() -> int: return bots["n"], func(n: int) -> void: bots["n"] = n)
	solo.handlers["restart_round"] = func(_a: Dictionary) -> GSResult: return GSResult.success("restarted")
	var all := func(_f: String) -> bool: return true
	var solo_ids: Array = solo.list(all).map(func(r: Dictionary) -> String: return r["id"])
	_check(solo_ids.has("bot_add") and solo_ids.has("bot_remove") and solo_ids.has("bot_clear") and solo_ids.has("restart_round"), "solo lists the bot rows and restart without a console")
	_check(not solo_ids.has("kick") and not solo_ids.has("changemap"), "solo lists no console-only rows")
	_check(solo.run("bot_add", {}, all).ok and bots["n"] == 3, "solo bot_add raises the game's count")
	_check(solo.run("bot_remove", {}, all).ok and bots["n"] == 2, "solo bot_remove lowers it")
	_check(solo.run("bot_clear", {}, all).ok and bots["n"] == 0, "solo bot_clear zeroes it")
	_check(solo.run("bot_remove", {}, all).ok and bots["n"] == 0, "and it never goes below zero")
	_check(not solo.run("bot_add", {}, _held_of([])).ok, "solo still needs the flag")
	_check(solo.run("restart_round", {}, all).value == "restarted", "solo restart_round runs the game's handler")
	var roster := _RosterWorld.new()
	var rh := GSGameAdminActions.roster_bot_handlers(roster, 100, func(i: int) -> String: return "Bot%d" % i)
	var ra := GSGameAdminActions.new(null)
	ra.handlers = rh
	_check(ra.run("bot_add", {}, all).ok and ra.run("bot_add", {}, all).ok and roster.players.size() == 3, "roster bots: two adds join beside the human")
	_check(roster.players.has(&"u100") and roster.players[&"u100"].is_bot and not roster.players[&"local"].is_bot, "roster bots are keyed from the first session and flagged")
	_check(ra.run("bot_remove", {}, all).ok and roster.players.size() == 2 and roster.players.has(&"local"), "roster bot_remove drops a bot, never the human")
	_check(ra.run("bot_clear", {}, all).ok and roster.players.size() == 1, "roster bot_clear leaves only the human")
	var wwb := GSGameWorkbench.new()
	GSGameAdminActions.solo_wiring(wwb, roster, 200, func(i: int) -> String: return "B%d" % i)
	wwb._build_actions(null)
	_check(wwb.actions.run("bot_add", {}, all).ok and roster.players.has(&"u200"), "solo_wiring: the bot rows run over the roster")
	_check(wwb.actions.run("restart_round", {}, all).ok and roster.started == 1, "solo_wiring: restart_round calls the world's start")
	wwb.free()
	var swb := GSGameWorkbench.new()
	swb.solo_handlers = {"bot_add": func(_a: Dictionary) -> GSResult: return GSResult.success("x")}
	swb._build_actions(null)
	_check(swb.actions != null and swb.actions.handlers.has("bot_add") and swb.actions.handlers.has("http_on"), "the workbench builds its table from solo_handlers when it has no console")
	swb.free()

func _check_port() -> void:
	# The web interface port: configurable, 0 picks a free one, a taken one falls back honestly and is not retried every tick.
	var squat := TCPServer.new()
	_check(squat.listen(0, "127.0.0.1") == OK, "a port to squat on")
	var taken := squat.get_local_port()
	for case: Dictionary in [{"port": taken, "name": "a taken port"}, {"port": 0, "name": "port 0"}]:
		var pwb := GSGameWorkbench.new()
		pwb.panel_mode = 1
		pwb.config = {"enabled": true, "port": case["port"], "token_file": "user://wb_port_check.token"}
		add_child(pwb)
		var started := pwb.start()
		var st := pwb.http_state()
		_check(started.ok and pwb.running_http and int(st["port"]) > 0 and int(st["port"]) != taken, "%s: the web interface runs on a free port, got %s" % [case["name"], str(st)])
		_check((int(st["fallback_from"]) == taken) == (int(case["port"]) == taken), "%s: the fallback is reported only when the asked port was taken" % case["name"])
		pwb.free()
	var cwb := GSGameWorkbench.new()
	cwb.panel_mode = 1
	cwb.config = {"enabled": true, "port": taken, "token_file": "user://wb_port_check.token"}
	_check(cwb.wanted_http_port() == taken, "workbench.port wins")
	cwb.config = {}
	_check(cwb.wanted_http_port() == GSGameServerSettings.HTTP_DEFAULT_PORT, "no config and no console: the default port")
	cwb.free()
	squat.stop()

func _check_toggle_key() -> void:
	# Toggle key reasons.
	var wb2 := GSGameWorkbench.new()
	wb2.dedicated = true
	_check(not wb2.denied_reason().is_empty(), "a refused key has a player-readable reason")
	wb2.free()



class _RosterPlayer:
	extends RefCounted
	var is_bot := false


class _RosterWorld:
	extends RefCounted
	var players: Dictionary = {&"local": _RosterPlayer.new()}
	var started := 0

	func start() -> void:
		started += 1

	func add_player(id: StringName, _name: String) -> _RosterPlayer:
		var who := _RosterPlayer.new()
		players[id] = who
		return who

	func remove_player(id: StringName) -> void:
		players.erase(id)

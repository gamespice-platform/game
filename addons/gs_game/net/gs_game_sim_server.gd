class_name GSGameSimServer
extends Node
## The authoritative game of a hosted solo session ([GSGameSimHost]): the same [GSServer] and game module a public
## server runs, on loopback. A game extends this with [method _build] and [method _setup].
## Flags after `--`: `--port N --ready PATH --cvar name=value` plus the game's own.

const CHANNEL := "gs_game.sim_server"
const REPORT_SEC := 5.0
## How long the server outlives its player, and how long it waits for one that never comes.
const GONE_SEC := 5.0
const NEVER_SEC := 120.0

var _server: GSServer = null
var _joined := false
var _alone_sec := 0.0
var _since_check := 0.0
var _proof := ""
var _module: GSGameModule = null


## Creates the game's world, loads its module and returns it; null after [method _die].
func _build(_server_node: GSServer) -> GSGameModule:
	await get_tree().process_frame
	return null


## The game's solo cvars (stand-ins and so on), before `--cvar`; false after [method _die].
func _setup(_server_node: GSServer) -> bool:
	return true


## Added to the `SIM_HOST ready` line.
func _ready_note() -> String:
	return ""


func _data_dir() -> String:
	return "user://sim_host"


func _ready() -> void:
	# Taken first, so nothing started later inherits it. "" from an older shell or by hand: nobody may edit.
	var proof := GSGameSimHost.take_proof()
	# Everything before this line is the engine and the main scene's scripts.
	_boot_stage("scripts")
	var port := int(GSGameSimHost.arg("--port"))
	if port <= 0:
		_die("no --port")
		return
	var data := _data_dir()
	var _made := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(data))
	var tick_rate := int(ProjectSettings.get_setting("physics/common/physics_ticks_per_second", 60))

	# The server first (whose tick rate the world reads), then the world, then the module: dedicated's order.
	var config := server_config(port, tick_rate, data)
	var server := GSServer.new()
	server.name = "Server"
	server.config = config
	server.config_file = ""
	server.auto_boot = false
	add_child(server)
	var booted: GSResult = await server.boot()
	if not booted.ok:
		_die("boot: %s" % booted.error.message)
		return
	_boot_stage("server")
	# Before the world: a map catalogue follows the packs as it is built, and the start map may be in one.
	await _mount_maps()
	_boot_stage("maps")
	var module: GSGameModule = await _build(server)
	if module == null:
		return
	_boot_stage("world and module")
	_trust_parent(module, proof)
	_take_calls(server, module, proof)
	if not _setup(server) or not _apply_cvars(server):
		return
	var ready_path := GSGameSimHost.arg("--ready")
	if ready_path != "":
		var f := FileAccess.open(ready_path, FileAccess.WRITE)
		if f == null:
			_die("cannot write %s" % ready_path)
			return
		var _stored := f.store_string(str(config.effective_enet_port()))
		f.close()
	_server = server
	_boot_stage("setup")
	print("SIM_HOST ready %s tick=%d" % [_ready_note(), Engine.physics_ticks_per_second])  # check-logging: allow print (the SIM_HOST lines are the bench output)
	if module.net != null:
		_report(module.net)


## The map packs the game's process downloaded, mounted here too: without this the server, which is what offers and
## loads maps, has only the ones in the build.
func _mount_maps() -> void:
	if GSGameMapPacks.declared_packs().is_empty():
		return
	var _cloud := GSGameStandaloneContent.install(self)
	var packs := GSGameMapPacks.install(self, null, true)
	if packs != null and not await packs.wait_mounted():
		GSLog.warn(CHANNEL, "the maps are still mounting; they are added when they are")


## Answers [method GSGameSimHost.call_server] from the process that started this one, and nobody else.
func _take_calls(server: GSServer, module: GSGameModule, proof: String) -> void:
	_proof = proof
	_module = module
	server.envelope.register(GSGameSimHost.CALL_KIND, _on_call.bind(server))
	server.envelope.register(GSGameSimHost.REPLY_KIND)


func _on_call(peer_id: int, payload: Dictionary, server: GSServer) -> void:
	var got := GSResult.fail(GSError.CODE_FORBIDDEN, "only the client that started this server may ask that")
	if _proof != "" and str(payload.get("proof", "")) == _proof:
		var args: Variant = payload.get("args")
		got = await _run_call(server, str(payload.get("op", "")), args if args is Dictionary else {})
	var _sent := server.send_kind(peer_id, GSGameSimHost.REPLY_KIND, {"id": int(payload.get("id", 0)),
		"ok": got.ok, "why": "" if got.ok else got.error.message, "value": got.value if got.ok else null})


## `line` runs a console line (its replies come back), `names` lists the bot settings and commands, `rows` the maps to
## choose from, `map` changes the map or course. A game may add its own.
func _run_call(server: GSServer, op: String, args: Dictionary) -> GSResult:
	match op:
		"line":
			var said: Array = []
			var ctx := GSCmdContext.console("", PackedStringArray())
			ctx.reply_sink = func(text: String) -> void: said.append(text)
			var _ran: GSResult = server.console.execute(str(args.get("line", "")), ctx)
			return GSResult.success(said)
		"names":
			var names: Array = []
			for one: String in server.console.cvar_names() + server.console.command_names():
				if one.begins_with("bot_") or one.contains("_bot_"):
					names.append(one)
			return GSResult.success(names)
		"rows":
			return GSResult.success(_map_rows())
		"map":
			return await _change_map(StringName(str(args.get("id", ""))), StringName(str(args.get("mode", ""))))
	return GSResult.fail(GSError.CODE_UNSUPPORTED, "no such call: %s" % op)


## The map menu's rows from the server's game, under whichever name its game gave them.
func _map_rows() -> Array:
	var game: Object = _module.game if _module != null else null
	for method: StringName in [&"map_rows", &"course_rows", &"layout_rows", &"bowl_rows", &"house_rows", &"mountain_rows"]:
		if game == null or not game.has_method(method):
			continue
		# Buses From Hell lists Workshop bowls beside its own.
		return game.call(method, game.get("workshop_index")) if method == &"bowl_rows" else game.call(method)
	return []


## The game object's own change, under whichever name its game gave it; the client has downloaded a pack map first.
func _change_map(id: StringName, mode: StringName) -> GSResult:
	var game: Object = _module.game if _module != null else null
	for method: StringName in [&"change_map_now", &"change_course_now", &"change_layout_now", &"change_bowl_now", &"change_house", &"set_mountain"]:
		if game == null or not game.has_method(method):
			continue
		var made: Variant
		if game.get_method_argument_count(method) >= 2 and mode != &"":
			made = await game.call(method, id, mode)
		else:
			made = await game.call(method, id)
		if made is GSResult:
			return made
		return GSResult.fail(GSError.CODE_INVALID, "the game refused %s" % id) if made is bool and not made else GSResult.success(id)
	return GSResult.fail(GSError.CODE_UNSUPPORTED, "this game has no map change")


## One line per boot step in the child's log, with the seconds since the engine started: where a slow boot went.
func _boot_stage(stage: String) -> void:
	print("SIM_HOST boot %s done at %.1f s" % [stage, Time.get_ticks_msec() / 1000.0])  # check-logging: allow print (the SIM_HOST lines are the bench output)


## The client that started this process may edit its workbench and maps: no admin account, no sv_workbench_remote.
func _trust_parent(module: GSGameModule, proof: String) -> void:
	if proof == "":
		return
	var bench := module.get(&"workbench") as GSGameWorkbench
	if bench != null and bench.remote_server != null:
		bench.remote_server.set(&"owner_proof", proof)


## The loopback server config: [param data] holds its admin, ban and audit files. No player cap.
static func server_config(port: int, tickrate: int, data: String) -> GSServerConfig:
	var config := GSServerConfig.new()
	config.hostname = "solo"
	config.port = port
	config.tickrate = tickrate
	config.max_players = 0
	config.bind_address = "127.0.0.1"
	config.transport_mode = "dual"
	config.rcon_password = ""
	config.admins_path = "%s/admins.json" % data
	config.bans_path = "%s/bans.json" % data
	config.audit_log_path = "%s/audit.jsonl" % data
	config.hibernate_when_empty = false
	config.startup_config = ""
	config.autoexec_config = ""
	config.query_enabled = false
	config.enet_share_udp_port = false
	# Off, or the process never ends: a thread blocked in a read of stdin is one Godot will not exit without.
	config.stdin_console_enabled = false
	# Only the player chats here, and the menus ask over chat.
	config.chat_rate_per_minute = 240
	config.log_level = "warn"
	return config


## Forces a cvar the game's solo rules set; an unknown name stops the host.
func _set_cvar(server: GSServer, cvar_name: String, value: String) -> bool:
	var cv: GSConVar = server.console.find_cvar(cvar_name)
	if cv == null:
		_die("no cvar %s" % cvar_name)
		return false
	cv.force_set(value)
	return true


## `--cvar name=value` (repeatable); an unknown name stops the host.
func _apply_cvars(server: GSServer) -> bool:
	var args := OS.get_cmdline_user_args()
	for k in args.size() - 1:
		if args[k] != "--cvar":
			continue
		var pair := args[k + 1].split("=", true, 1)
		if pair.size() != 2:
			_die("--cvar %s: name=value" % args[k + 1])
			return false
		if not _set_cvar(server, pair[0], pair[1]):
			return false
	return true


func _process(delta: float) -> void:
	# A solo client that crashed cannot tell its server to stop: the server ends once its one remote player is gone
	# for a while, or when none ever came. (A process cannot ask after its parent.)
	_since_check += delta
	if _since_check < 1.0 or _server == null:
		return
	_alone_sec = 0.0 if _remote_players() > 0 else _alone_sec + _since_check
	_since_check = 0.0
	_joined = _joined or _alone_sec == 0.0
	if _alone_sec >= (GONE_SEC if _joined else NEVER_SEC):
		get_tree().quit(0)


func _remote_players() -> int:
	var count := 0
	for session: GSClientSession in _server.sessions():
		if not session.local:
			count += 1
	return count


## Every few seconds, one line: the tick rate held and what a tick cost (gs-net server counters).
func _report(net: GSNetManager) -> void:
	var last: Dictionary = net.perf_counters()
	var t0 := Time.get_ticks_usec()
	while is_inside_tree():
		await get_tree().create_timer(REPORT_SEC).timeout
		var now: Dictionary = net.perf_counters()
		var secs := (Time.get_ticks_usec() - t0) / 1.0e6
		var ticks := maxi(1, int(now[&"server_ticks"]) - int(last[&"server_ticks"]))
		var held := ticks / secs
		var sim_ms := (int(now[&"server_sim_usec"]) - int(last[&"server_sim_usec"])) / 1000.0 / ticks
		print("SIM_HOST %.1f ticks/s of %d | sim %.3f ms/tick send %.3f ms/tick" % [  # check-logging: allow print (the SIM_HOST lines are the bench output)
			held, Engine.physics_ticks_per_second, sim_ms,
			(int(now[&"server_send_usec"]) - int(last[&"server_send_usec"])) / 1000.0 / ticks])
		if held < Engine.physics_ticks_per_second * 0.95:
			GSLog.warn(CHANNEL, "behind real time: %.1f of %d ticks/s (a tick costs %.1f ms)" % [held, Engine.physics_ticks_per_second, sim_ms])
		last = now
		t0 = Time.get_ticks_usec()


func _die(why: String) -> void:
	printerr("gs sim server: ", why)
	get_tree().quit(1)

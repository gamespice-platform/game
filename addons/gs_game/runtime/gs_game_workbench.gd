class_name GSGameWorkbench
extends Node

## Hosts GameSpice Workbench in a game: the in-game panel (`;` or console `workbench`; editor, debug builds, listen hosts) and,
## when `workbench.enabled: true` is in cfg/server.yml, the loopback HTTP page. Use: `add_set`, `add_child`, `start`.

const CHANNEL := "game.workbench"
const _Feed := preload("res://addons/gs_game/runtime/gs_game_workbench_feed.gd")
const API_SCRIPT := "res://addons/gs_workbench/gs_workbench_api.gd"
const OVERLAY_SCRIPT := "res://addons/gs_workbench/gs_workbench_overlay.gd"
const HTTP_SCRIPT := "res://addons/gs_workbench/gs_workbench_http.gd"
const EXPORT_SCRIPT := "res://addons/gs_workbench/gs_workbench_export.gd"
## The actor of whoever sits at this machine; allowed only where [method local_allowed] says so.
const LOCAL_ACTOR := "workbench-local"
const TOGGLE_ACTION := &"gs_workbench_toggle"
const DEFAULT_TOKEN_FILE := "user://workbench.token"

signal open_changed(open: bool)
## A panel was built after [method start] (a remote admin's, once the server allows it); the host mounts it.
signal panel_built(panel: Control)
## The toggle key was pressed but no panel can open (online without the server's grant, or a dedicated host). [param reason] is player-readable.
signal denied(reason: String)

## -1 follows [method default_panel], 0 never, 1 always.
@export_enum("auto", "off", "on") var panel_mode: int = 0
## The InputMap action that opens and closes the panel. GameSpice Menu's Controls page lists and persists it (`bind_workbench`); [method ensure_action] gives it the semicolon when nothing registered it.
@export var toggle_action: StringName = TOGGLE_ACTION
## Callable() -> bool: the player is typing somewhere the focus owner does not show (the chat box, the console line). The key is ignored while it is true.
var typing_fn: Callable = Callable()
@export var layer: int = 125
## Callable() -> bool: this process hosts a listen game. Unset means no.
var listen_host_fn: Callable = Callable()
## Build the panel's nodes on the first open instead of at start (about 50 nodes a player who never presses the key pays for).
## On by default on web: the workbench start with its panel took 1.1 s of hide-n-seek's one 11.9 s opening frame (web-6-18-s-single-1).
var lazy_panel: bool = OS.has_feature("web")
var _panel_pending := false
## True on a dedicated server, where no panel is built (HTTP can still run).
var dedicated: bool = false
## Callable() -> bool: this process is connected to somebody else's server. While it is, even an editor or debug build is not trusted locally; the server decides.
var remote_fn: Callable = Callable()
## Set on a connected client: the panel is built only while the server says this player holds a workbench flag, and edits are forwarded to it.
var remote_client: GSGameWorkbenchRemoteClient = null
## The server half, set by [method serve_remote]; remote admins act as `remote:<uid>`.
var remote_server: GSGameWorkbenchRemote = null
## Callable(actor, flag) -> bool for actors other than [constant LOCAL_ACTOR] (the console's or admin manager's permit).
var permit_fn: Callable = Callable()
## Callable() -> {cvar: value} of cvars changed from the shipped default, for the export.
var cvars_fn: Callable = Callable()
## On by default: with GameSpice Auth running a ticket key, a connect ticket is also accepted as the bearer ([GSGameWorkbenchAuth]).
var accounts: bool = true
## Callable(token) -> identity or null, replacing the ticket check. Unset means gs-auth's offline ticket check.
var account_resolver: Callable = Callable()
## Callable(uid, flag) -> bool for a listed account; unset means [member permit_fn].
var account_permit_fn: Callable = Callable()
## The account gate once attached; null without GameSpice Auth, a ticket key or `admin_uids` / `admin_groups` to resolve.
var account_gate: RefCounted = null
## The `workbench:` block; read from cfg/server.yml by [method start] when empty.
var config: Dictionary = {}

var api: RefCounted = null
var http: RefCounted = null
var overlay: Control = null
var exporter: RefCounted = null
var running_http := false
## True once an admin switched the web interface by hand: from then on the cvar wins over cfg/server.yml.
var _http_switch_seen := false
## Set when the listener could not start; the 0.5 s sync does not retry until the switch is used again.
var _http_failed := false
## The port actually bound (0 while not running), and the one that was asked for when it was in use.
var http_port := 0
var http_port_fallback_from := -1

## Offer the GSServer's [constant THREAD_CVARS] as a set; Save writes `cfg/server/addon/gs_server/threads/server.yml`, applied at the next start.
var thread_cvars: bool = true

## Offer the relevance cvars (net_interest_radius, net_far_every, net_far_distance) as a set; Save writes `cfg/server/addon/gs_server/relevance/server.yml`, applied at the next start (the console changes them at once).
var relevance_cvars: bool = true

## Offer the NPC level-of-detail cvars (npc_lod*, npc_sense_quiet) as a set; Save writes `cfg/server/addon/gs_server/npclod/server.yml`, applied at the next start.
var npc_lod_cvars: bool = true

## The server's thread cvars and their profile types.
const THREAD_CVARS := {"sv_worker_threads": "int", "sv_threads_net": "bool", "sv_threads_npc": "bool", "net_native": "bool", "net_native_interest": "bool", "map_load_threads": "int"}
const THREADS_KIND := "threads"
const RELEVANCE_KIND := "relevance"
const NPC_LOD_KIND := "npclod"
const _Relevance := preload("res://addons/gs_game/net/gs_game_relevance.gd")
const THREADS_ADDON := "gs_server"
## The one profile id a cvar set has.
const CVAR_SET_ID := "server"
## Offer every console cvar as a workbench set ([GSGameServerSettings]); admin-only ones need [constant GSGameServerSettings.ADMIN_FLAG].
var server_settings: bool = true
## kind -> flag a remote admin needs for that kind on top of the ordinary edit flag (filled by [method start]).
var kind_flags: Dictionary = {}
## The admin action table ([GSGameAdminActions]); built by [method start] when the server has a console.
var actions: GSGameAdminActions = null
## Game-supplied "restart_round" (Callable(args) -> GSResult); unset hides that action.
var restart_round_fn: Callable = Callable()
## Admin actions a game does itself when it has no server console (solo): id -> Callable(args) -> GSResult, ids as in [GSGameAdminActions]
## (`bot_add`, `bot_remove`, `bot_clear` from [method GSGameAdminActions.bot_handlers], `changemap`, ...). Set before [method start]; ignored once a server console exists.
var solo_handlers: Dictionary = {}

## The panel's Players page: Callable() -> Array of {id, name, sub, tags, ping, bot}. Unset lists the server's players, plus [member solo_players_fn].
var players_fn: Callable = Callable()
## The panel's Match page: Callable() -> {maps: Array of ids or {id, label, hint}, current: String}. Unset asks the server's `map` command (or its games).
var maps_fn: Callable = Callable()
## The game's own roster when there is no server session for it (solo, bots); [method GSGameAdminActions.solo_wiring] sets it.
var solo_players_fn: Callable = Callable()
var _net_host: Node = null
## Keeps the open panel's pages current and says remote refusals on it.
var _feed: RefCounted = null

## Who the server console's `workbench` command acts as; permitted only while that command runs.
const SERVER_ACTOR := "server-console"
var _in_server_command := false
var _sets: Array = []
var _labels: Dictionary = {}
var _canvas: CanvasLayer = null


## Whether the panel is wanted when nothing says otherwise: editor, debug build or listen host.
static func default_panel(editor: bool, debug: bool, listen: bool, is_dedicated: bool) -> bool:
	return not is_dedicated and (editor or debug or listen)


## The panel's actor is trusted only where the player owns the process.
static func local_allowed(editor: bool, debug: bool, listen: bool, remote: bool = false) -> bool:
	return listen or (not remote and (editor or debug))


static func available() -> bool:
	return ResourceLoader.exists(API_SCRIPT) and ResourceLoader.exists(OVERLAY_SCRIPT)


func add_set(set: Object, label: String = "") -> void:
	_sets.append(set)
	if not label.is_empty():
		_labels[set.get("rel_path")] = label


## Builds the api over [param runtime] (a fresh one when null) and opens what is wanted. Value: true when something is live.
func start(runtime: Object = null) -> GSResult:
	if not available():
		GSLog.info(CHANNEL, "gs-workbench is not in this build: no workbench")
		return GSResult.success(false)
	if config.is_empty():
		var http_script: GDScript = load(HTTP_SCRIPT)
		config = http_script.call("read_config")
	var api_script: GDScript = load(API_SCRIPT)
	api = api_script.new(runtime)
	var server := GSRegistry.get_node_service(GSServer.SERVICE) as GSServer
	if server != null and server.console != null:
		if thread_cvars:
			var made := cvar_set(server.console, THREAD_CVARS, THREADS_KIND, THREADS_ADDON)
			if made != null:
				bind_cvar_set(made, api.get("runtime"), server.console)
				add_set(made, "Server threads")
		if relevance_cvars:
			_Relevance.ensure_cvars(server.console)
			var rel := cvar_set(server.console, _Relevance.TYPES, RELEVANCE_KIND, THREADS_ADDON)
			if rel != null:
				bind_cvar_set(rel, api.get("runtime"), server.console)
				add_set(rel, "Relevance (saved values apply at next start)")
		if npc_lod_cvars:
			GSGameNpcLod.ensure_cvars(server.console)
			var lod := cvar_set(server.console, GSGameNpcLod.TYPES, NPC_LOD_KIND, THREADS_ADDON)
			if lod != null:
				bind_cvar_set(lod, api.get("runtime"), server.console)
				add_set(lod, "NPC level of detail")
	if server != null and server.console != null:
		_start_server_tools(server)
	elif remote_client == null:
		_build_actions(null)
	for s in _sets:
		api.call("add_set", s)
	ensure_action(toggle_action)
	var editor := OS.has_feature("editor")
	var debug := OS.is_debug_build()
	var listen: bool = listen_host_fn.is_valid() and bool(listen_host_fn.call())
	api.set("permit", func(actor: Variant, flag: String) -> bool:
		if actor is String and actor == LOCAL_ACTOR:
			return local_allowed(editor, debug, listen, remote_fn.is_valid() and bool(remote_fn.call()))
		if actor is String and actor == GSGameWorkbenchRemoteClient.ACTOR:
			return remote_client != null and remote_client.permit(actor, flag)
		if actor is String and actor == SERVER_ACTOR:
			return _in_server_command
		if actor is String and (actor as String).begins_with(GSGameWorkbenchRemote.ACTOR_PREFIX):
			return remote_server != null and remote_server.permit_actor(actor, flag)
		return permit_fn.is_valid() and bool(permit_fn.call(actor, flag)))
	_attach_accounts()
	var export_script: GDScript = load(EXPORT_SCRIPT)
	exporter = export_script.new(api)
	_configure_exporter(exporter)
	var want_panel := panel_mode == 2 or (panel_mode == 0 and bool(config.get("panel", default_panel(editor, debug, listen, dedicated))))
	if dedicated or panel_mode == 1:
		want_panel = false
	if remote_client != null:
		# Nobody gets a panel node until the server says so; the node is freed again if it takes the flag back.
		api.set("forward", func(req: Dictionary) -> void: remote_client.request(req))
		remote_client.access_changed.connect(_on_remote_access)
		if remote_client.allowed:
			_on_remote_access(true)
	elif want_panel and lazy_panel:
		_panel_pending = true
	elif want_panel:
		_build_panel()
	_watch_http_cvars()
	var res := _start_http()
	if not res.ok:
		if bool(config.get("enabled", false)):
			return res
		GSLog.warn(CHANNEL, "workbench web interface did not start (on by default); continuing without it", {"error": res.error.message})
	return GSResult.success(overlay != null or _panel_pending or running_http)


## A profile set over [param types] ({cvar name: "int" | "bool" | "float" | "string"}) of [param console]'s cvars, one implicit id [constant CVAR_SET_ID]; names that are not cvars are left out. Null when none is.
static func cvar_set(console: GSConsole, types: Dictionary, kind: String, addon: String = "") -> GSProfileSet:
	var fields: Array = []
	for name: String in types:
		var c := console.find_cvar(name)
		if c == null:
			continue
		var opts := {"description": c.description}
		if c.has_min:
			opts["min"] = c.min_value
		if c.has_max:
			opts["max"] = c.max_value
		fields.append(GSProfileSet.field(name, types[name], _cvar_value(c, types[name]), opts))
	if fields.is_empty():
		return null
	var made := GSProfileSet.create(addon, "", kind, fields)
	made.implicit_ids = PackedStringArray([CVAR_SET_ID])
	return made


## Applies a saved file of [param set] to the cvars, then follows [param runtime]'s edits of it into them. Value: the cvars the file set.
static func bind_cvar_set(set: GSProfileSet, runtime: GSProfileRuntime, console: GSConsole) -> int:
	var pushed := {}
	for f: Dictionary in set.schema:
		pushed[f["name"]] = f["default"]
	var applied := 0
	var loaded := set.load_profile(CVAR_SET_ID)
	if loaded.ok:
		var p: GSProfile = loaded.value
		for path in p.file_keys:
			var name := String(path).split(".")[0]
			if pushed.has(name) and _push_cvar(console, name, p.values[name]):
				pushed[name] = p.values[name]
				applied += 1
	if applied > 0:
		GSLog.info(CHANNEL, "saved cvars applied", {"kind": set.rel_path, "cvars": applied})
	if runtime != null:
		runtime.profile_changed.connect(func(kind: String, id: String, _rev: int) -> void:
			if kind != set.rel_path or id != CVAR_SET_ID:
				return
			var now := set.load_profile(CVAR_SET_ID)
			if not now.ok:
				return
			var values: Dictionary = (now.value as GSProfile).values
			# Only what this edit moved: a cvar changed at the console since is left alone.
			for name: String in pushed:
				if values.has(name) and str(values[name]) != str(pushed[name]):
					pushed[name] = values[name]
					_push_cvar(console, name, values[name]))
	return applied


static func _cvar_value(c: GSConVar, type: String) -> Variant:
	match type:
		"int":
			return c.get_int()
		"bool":
			return c.get_bool()
		"float":
			return c.get_float()
	return c.get_string()


static func _push_cvar(console: GSConsole, name: String, value: Variant) -> bool:
	var text := ("1" if value else "0") if value is bool else str(value)
	var res := console.set_cvar(name, text)
	if not res.ok:
		GSLog.warn(CHANNEL, "cvar refused the workbench value", {"cvar": name, "value": text, "error": res.error.message})
	return res.ok


func _attach_accounts() -> void:
	if not accounts:
		return
	var resolver := account_resolver
	if not resolver.is_valid():
		resolver = GSGameWorkbenchAuth.ticket_resolver(GSRegistry.get_node_service(GSGameWorkbenchAuth.AUTH_SERVICE))
	var permit: Callable = account_permit_fn if account_permit_fn.is_valid() else permit_fn
	account_gate = GSGameWorkbenchAuth.attach(self, resolver, permit)
	if account_gate != null:
		GSLog.info(CHANNEL, "workbench accepts gs-auth accounts")


## Answers requests from admin clients through this workbench's api. Value: the [GSGameWorkbenchRemote], whose message must already be registered by [method GSGameWorkbenchRemote.serve] on [param net].
func serve_remote(net: GSNetManager) -> GSGameWorkbenchRemote:
	var remote := GSGameWorkbenchRemote.of(net)
	if remote == null:
		return null
	remote.api = api
	remote.kind_flags = kind_flags
	remote.actions = actions
	remote.feed_fn = feed_data
	_net_host = net
	remote.bind_server(GSRegistry.get_node_service(GSServer.SERVICE))
	remote_server = remote
	return remote


## What an export holds and an import does. Edits saved in earlier sessions belong in the file only where the saved files are this player's own (solo, or a server process this game started) or the server's; an import always saves, or it would be gone at the next start.
func _configure_exporter(e: Object) -> void:
	if cvars_fn.is_valid():
		e.set("cvars_provider", cvars_fn)
	if &"include_saved" in e:
		e.set("include_saved", remote_client == null or remote_client.owner)
		e.set("save_imports", true)


func _on_remote_access(allowed: bool) -> void:
	if exporter != null:
		_configure_exporter(exporter)
	if overlay != null:
		_configure_exporter(overlay.get("exporter"))
	if allowed and overlay == null and api != null and not dedicated:
		_build_panel(GSGameWorkbenchRemoteClient.ACTOR)
	elif not allowed and overlay != null:
		_drop_panel()


func _drop_panel() -> void:
	var was_open := is_open()
	if _canvas != null and is_instance_valid(_canvas):
		_canvas.queue_free()
	_canvas = null
	overlay = null
	if _feed != null:
		_feed.call(&"detach")
		_feed = null
	if was_open:
		open_changed.emit(false)


func _build_panel(actor: String = LOCAL_ACTOR) -> void:
	var o_script: GDScript = load(OVERLAY_SCRIPT)
	var built: Variant = o_script.call("create", api, actor, _labels)
	if not (built is Control):
		GSLog.info(CHANNEL, "gs-menu or gs-ui is not linked: no workbench panel")
		return
	overlay = built
	overlay.visible = false
	_configure_exporter(overlay.get("exporter"))
	_canvas = CanvasLayer.new()
	_canvas.name = "WorkbenchLayer"
	_canvas.layer = layer
	add_child(_canvas)
	_canvas.add_child(overlay)
	overlay.connect(&"closed", func() -> void: open_changed.emit(false))
	if actor != GSGameWorkbenchRemoteClient.ACTOR:
		_feed = _Feed.local(overlay, feed_data)
	elif remote_client != null:
		_feed = _Feed.remote(overlay, remote_client)
	_attach_actions(actor)
	GSLog.info(CHANNEL, "workbench panel ready", {"action": String(toggle_action)})
	panel_built.emit(overlay)


## Gives the panel its "Server actions" card: the local table on a host, the server's list (asked over the wire) on a remote admin's client.
func _attach_actions(actor: String) -> void:
	if overlay == null or not overlay.has_method(&"add_actions"):
		return
	if actor == GSGameWorkbenchRemoteClient.ACTOR:
		if remote_client != null:
			_feed.call(&"actions")
		return
	var rows := action_rows(actor)
	if not rows.is_empty():
		var holder := {}
		holder["run"] = func(id: String, args: Dictionary) -> Variant:
			var res: Variant = run_action(id, args, actor)
			# The rows that depend on state (the web interface switch) change with the action.
			overlay.call_deferred(&"add_actions", action_rows(actor), holder["run"])
			if _feed != null:
				_feed.call_deferred(&"refresh")
			return res
		overlay.call(&"add_actions", rows, holder["run"])


func _start_http() -> GSResult:
	if running_http or not http_wanted():
		return GSResult.success(0)
	var cfg := config.duplicate(true)
	cfg["enabled"] = true
	var token_file := str(cfg.get("token_file", DEFAULT_TOKEN_FILE))
	cfg["token_file"] = token_file
	if not FileAccess.file_exists(token_file) and token_file.begins_with("user://"):
		var made := _make_token(token_file)
		if not made.ok:
			return made
	cfg["bind"] = cfg.get("bind", "127.0.0.1")
	var wanted_port := wanted_http_port()
	cfg["port"] = wanted_port
	var http_script: GDScript = load(HTTP_SCRIPT)
	http = http_script.new(api)
	http_port_fallback_from = -1
	var res: GSResult = http.call("start_from_config", cfg)
	if not res.ok and wanted_port != 0 and res.error != null and str(res.error.message).begins_with("listen "):
		# Taken (a second server or a concurrent suite): say so, then take a free port instead of failing.
		GSLog.warn(CHANNEL, "workbench http port in use; using a free port", {"port": wanted_port, "error": res.error.message})
		http_port_fallback_from = wanted_port
		http = http_script.new(api)
		cfg["port"] = 0
		res = http.call("start_from_config", cfg)
	if not res.ok:
		GSLog.result(CHANNEL, "workbench http", res)
		http = null
		_http_failed = true
		return res
	http_port = int(res.value)
	running_http = true
	GSLog.info(CHANNEL, "workbench http listening", {"bind": cfg["bind"], "port": http_port, "token_file": ProjectSettings.globalize_path(token_file)})
	return res


## The port to ask for: cfg/server.yml `workbench.port`, else the `sv_workbench_http_port` cvar, else 8790. 0 means any free port.
func wanted_http_port() -> int:
	if config.has("port"):
		return clampi(int(config["port"]), 0, 65535)
	var cv := _http_cvar(GSGameServerSettings.HTTP_PORT_CVAR)
	return clampi(cv.get_int(), 0, 65535) if cv != null else GSGameServerSettings.HTTP_DEFAULT_PORT


func _http_cvar(name: String) -> GSConVar:
	var server := GSRegistry.get_node_service(GSServer.SERVICE) as GSServer
	return server.console.find_cvar(name) if server != null and server.console != null else null


## Whether the web interface may run now. The admin's `sv_workbench_http_allowed 0` forbids it outright; otherwise cfg/server.yml's
## `workbench.enabled` decides when it is set, and the `sv_workbench_http` cvar (on by default) when it is not. Without a server console, only the config.
func http_wanted() -> bool:
	var allowed := _http_cvar(GSGameServerSettings.HTTP_ALLOWED_CVAR)
	if allowed != null and not allowed.get_bool():
		return false
	var want := _http_cvar(GSGameServerSettings.HTTP_CVAR)
	if want != null and _http_switch_seen:
		return want.get_bool()
	if config.has("enabled"):
		return bool(config["enabled"])
	return want != null and want.get_bool()


## What the panel and the remote client show for the web interface: {allowed, enabled, running, bind, port}.
func http_state() -> Dictionary:
	var allowed := _http_cvar(GSGameServerSettings.HTTP_ALLOWED_CVAR)
	return {"allowed": allowed == null or allowed.get_bool(), "enabled": http_wanted(), "running": running_http,
		"bind": str(config.get("bind", "127.0.0.1")), "port": http_port if running_http else wanted_http_port(),
		"fallback_from": http_port_fallback_from, "failed": _http_failed}


## Switches the web interface on or off at runtime. Fails when the admin forbids it (`sv_workbench_http_allowed 0`).
func set_http_enabled(on: bool) -> GSResult:
	var allowed := _http_cvar(GSGameServerSettings.HTTP_ALLOWED_CVAR)
	if on and allowed != null and not allowed.get_bool():
		return GSResult.fail(GSError.CODE_FORBIDDEN, "the web interface is forbidden on this server (sv_workbench_http_allowed 0)")
	var cv := _http_cvar(GSGameServerSettings.HTTP_CVAR)
	_http_switch_seen = true
	_http_failed = false
	if cv != null:
		cv.force_set("1" if on else "0")
	else:
		config["enabled"] = on
	return _sync_http()


## The web interface follows its cvars: a change (console, admin, a saved profile) syncs once, nothing polls.
func _watch_http_cvars() -> void:
	for name: String in [GSGameServerSettings.HTTP_CVAR, GSGameServerSettings.HTTP_ALLOWED_CVAR, GSGameServerSettings.HTTP_PORT_CVAR]:
		var cv := _http_cvar(name)
		if cv != null and not cv.changed.is_connected(_on_http_cvar):
			cv.changed.connect(_on_http_cvar)


func _on_http_cvar(_old: String, _new: String) -> void:
	_http_failed = false
	if api != null:
		var _r := _sync_http()


## Starts or stops the listener so it matches [method http_wanted].
func _sync_http() -> GSResult:
	var want := http_wanted()
	if want and not running_http:
		if _http_failed:
			return GSResult.success(false)
		if api == null:
			return GSResult.fail(GSError.CODE_STATE, "workbench is not running")
		return _start_http()
	if not want and running_http:
		if http != null:
			http.call("stop")
		http = null
		running_http = false
		http_port = 0
		GSLog.info(CHANNEL, "workbench http stopped")
	return GSResult.success(running_http)


## A fresh random token in [param path], for a developer's machine; a deployment names its own token_file.
func _make_token(path: String) -> GSResult:
	var crypto := Crypto.new()
	var token := crypto.generate_random_bytes(24).hex_encode()
	var wrote := GSPaths.write_text(path, token + "\n")
	if wrote.ok:
		GSWeb.sync_filesystem()
	return wrote


## What this process's match shows on the panel: {players, maps, current}.
func feed_data() -> Dictionary:
	return _Feed.data(GSRegistry.get_node_service(GSServer.SERVICE) as GSServer, players_fn, solo_players_fn, maps_fn, [self, _net_host])


func _process(delta: float) -> void:
	if remote_server != null:
		remote_server.poll()
	if _feed != null and is_open():
		_feed.call(&"tick", delta)
	if running_http and http != null:
		http.call("poll")


## In [method Node._input]: a menu, HUD or pointer-capture layer that eats the key must not leave it dead. [method handle_key] ignores typing.
func _input(event: InputEvent) -> void:
	if not is_toggle_key(event):
		return
	var focus: Control = get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	if overlay == null and not _panel_pending:
		if not text_has_focus(focus) and not (typing_fn.is_valid() and bool(typing_fn.call())):
			var why := denied_reason()
			GSLog.warn(CHANNEL, "workbench key pressed but no panel", {"reason": why})
			denied.emit(why)
			get_viewport().set_input_as_handled()
		return
	if handle_key(event, focus):
		get_viewport().set_input_as_handled()


func _start_server_tools(server: GSServer) -> void:
	var console := server.console
	GSGameServerSettings.ensure_cvars(console)
	if server_settings:
		var skip := {}
		for name: String in THREAD_CVARS:
			skip[name] = true
		for name: String in _Relevance.TYPES:
			skip[name] = true
		for name: String in GSGameNpcLod.TYPES:
			skip[name] = true
		kind_flags = GSGameServerSettings.install(self, console, api.get("runtime"), skip)
		if remote_server != null:
			remote_server.kind_flags = kind_flags
	_build_actions(console)
	if remote_server != null:
		remote_server.actions = actions
	if dedicated and console.find_command("workbench") == null:
		var _c: Variant = console.command("workbench", _server_command, "Saved tuning and map edits: workbench export | import <folder or zip>", "root")


## The server console's `workbench`: the console has already checked the caller holds root.
func _server_command(ctx: GSCmdContext) -> void:
	var args := ctx.args
	if args.is_empty() or not ["export", "import"].has(args[0]):
		ctx.reply("usage: workbench export | import <folder or zip>")
		return
	_in_server_command = true
	var out: Variant = _transfer(args, SERVER_ACTOR)
	_in_server_command = false
	if out is GSResult:
		ctx.reply("workbench: " + (out as GSResult).error.message)
		return
	for line: String in out:
		ctx.reply(line)


## `export` and `import <folder or zip>` as [param actor]. The lines to print, or the failed GSResult.
func _transfer(args: PackedStringArray, actor: String) -> Variant:
	if exporter == null:
		return GSResult.fail(GSError.CODE_STATE, "workbench is not running")
	if args[0] == "export":
		var res: GSResult = exporter.call("export_changes")
		if not res.ok:
			return res
		return PackedStringArray(["exported to " + ProjectSettings.globalize_path(res.value["dir"]), "zip: " + ProjectSettings.globalize_path(res.value["zip"])])
	var path := " ".join(args.slice(1)).strip_edges()
	if path.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "usage: workbench import <folder or zip>")
	if not FileAccess.file_exists(path) and not DirAccess.dir_exists_absolute(path):
		return GSResult.fail(GSError.CODE_IO, "no such file or folder: " + path)
	var got: GSResult = exporter.call("import_source", actor, path)
	if not got.ok:
		return got
	var v: Dictionary = got.value
	var lines := PackedStringArray(["imported %d values, saved %d profiles" % [int(v.get("applied", 0)), int(v.get("saved", 0))]])
	for s: Variant in v.get("skipped", []):
		lines.append("skipped: " + str(s))
	return lines


## The action table over [param console] (null solo), with the web interface switch, the restart and the game's [member solo_handlers].
func _build_actions(console: GSConsole) -> void:
	actions = GSGameAdminActions.new(console)
	if console == null:
		for id: String in solo_handlers:
			actions.handlers[id] = solo_handlers[id]
	actions.handlers["http_on"] = func(_a: Dictionary) -> GSResult:
		var r := set_http_enabled(true)
		return r if not r.ok else GSResult.success("web interface on")
	actions.handlers["http_off"] = func(_a: Dictionary) -> GSResult:
		var r := set_http_enabled(false)
		return r if not r.ok else GSResult.success("web interface off")
	actions.available["http_on"] = func() -> bool: return bool(http_state()["allowed"]) and not running_http
	actions.available["http_off"] = func() -> bool: return bool(http_state()["allowed"]) and running_http
	if restart_round_fn.is_valid():
		actions.handlers["restart_round"] = restart_round_fn
	actions.changer_fn = func() -> Callable: return _Feed.changer([self, _net_host])


## Runs admin action [param id] as [param actor] (the local player by default); the table re-checks the flag.
func run_action(id: String, args: Dictionary = {}, actor: Variant = LOCAL_ACTOR) -> GSResult:
	if actions == null or api == null:
		return GSResult.fail(GSError.CODE_STATE, "admin actions are not available here")
	var held := func(flag: String) -> bool: return bool(api.call("permits", actor, flag))
	return actions.run(id, args, held, str(actor))


## The rows [param actor] may use now.
func action_rows(actor: Variant = LOCAL_ACTOR) -> Array:
	if actions == null or api == null:
		return []
	return actions.list(func(flag: String) -> bool: return bool(api.call("permits", actor, flag)))


## Why no panel exists right now, in words a player can read.
func denied_reason() -> String:
	if dedicated:
		return "The workbench is not available on a dedicated server."
	if remote_client != null:
		return "The server has not granted you the workbench (needs an admin account and sv_workbench_remote 1)."
	return "The workbench is not available in this build."


## Toggles the panel when [param event] is the toggle action's press and nobody is typing. True when it did.
func handle_key(event: InputEvent, focus_owner: Control = null) -> bool:
	if not is_toggle_key(event):
		return false
	if text_has_focus(focus_owner) or (typing_fn.is_valid() and bool(typing_fn.call())):
		return false
	toggle()
	return true


## Whether [param event] opens or closes the workbench: [member toggle_action], or F8 unless the game bound F8 to something of its own.
func is_toggle_key(event: InputEvent) -> bool:
	var key := event as InputEventKey
	if key == null:
		return false
	if key.is_action_pressed(toggle_action, false, true):
		return true
	if not key.pressed or key.echo or (key.physical_keycode != KEY_F8 and key.keycode != KEY_F8) or key.get_modifiers_mask() != 0:
		return false
	for name: StringName in InputMap.get_actions():
		if name != toggle_action and not String(name).begins_with("ui_") and InputMap.event_is_action(key, name, true):
			return false
	return true


## Gives [constant TOGGLE_ACTION] the semicolon unless something (GameSpice Menu's bindings) already registered it.
static func ensure_action(action: StringName = TOGGLE_ACTION) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_SEMICOLON
	InputMap.action_add_event(action, key)


## Whether [param focus] is a text control the player is typing in: a LineEdit, TextEdit or CodeEdit that is editable (the chat and console lines, every GameSpice Menu text field).
static func text_has_focus(focus: Control) -> bool:
	if focus is LineEdit:
		return (focus as LineEdit).editable
	if focus is TextEdit:
		return (focus as TextEdit).editable
	return false


## Whether a panel exists or is built on first use: the pause menu's Server page shows its button only then. Joins group `gs_workbench` so a menu finds it with no wiring.
func usable() -> bool:
	return overlay != null or _panel_pending


func _enter_tree() -> void:
	add_to_group(&"gs_workbench")


func is_open() -> bool:
	return overlay != null and overlay.visible


func toggle() -> void:
	if is_open():
		overlay.call("close")
	else:
		open()


func open() -> void:
	if overlay == null and _panel_pending:
		_panel_pending = false
		_build_panel()
	if overlay == null:
		return
	if remote_client == null:
		_attach_actions(LOCAL_ACTOR) # The match may be newer than the panel.
	overlay.call("open")
	if _feed != null:
		_feed.call(&"refresh")
	open_changed.emit(true)


## The `workbench` console command: open, close, export, import, http.
func console_command(args: PackedStringArray) -> Variant:
	var verb := args[0] if args.size() > 0 else "toggle"
	match verb:
		"open", "toggle", "close":
			if overlay == null:
				if remote_client != null:
					return "workbench: not allowed"
				return GSResult.fail(GSError.CODE_STATE, "no workbench panel in this build or process")
			if verb == "open" or (verb == "toggle" and not is_open()):
				open()
			else:
				overlay.call("close")
			return "workbench " + ("open" if is_open() else "closed")
		"export":
			return _transfer(args, "")
		"import":
			return _transfer(args, LOCAL_ACTOR if remote_client == null else GSGameWorkbenchRemoteClient.ACTOR)
		"http":
			var sub := args[1] if args.size() > 1 else "status"
			if sub == "on" or sub == "off":
				var r := set_http_enabled(sub == "on")
				return r if not r.ok else "http " + sub
			var st := http_state()
			return "http " + (JSON.stringify(http.call("describe")) if running_http else ("off (forbidden: sv_workbench_http_allowed 0)" if not bool(st["allowed"]) else "off (workbench http on)"))
		"action":
			if args.size() < 2:
				var ids := PackedStringArray()
				for row: Dictionary in action_rows():
					ids.append(str(row["id"]))
				return "actions: " + ", ".join(ids)
			var params := {}
			var names: Array = actions.row_of(args[1]).get("args", []) if actions != null else []
			for i in names.size():
				if args.size() > 2 + i:
					params[names[i]] = args[2 + i]
			var done := run_action(args[1], params)
			return done if not done.ok else str(done.value)
	return GSResult.fail(GSError.CODE_INVALID, "usage: workbench [open|close|toggle|export|import <folder or zip>|http [on|off]|action <id> [args]]")


func stop() -> void:
	if http != null:
		http.call("stop")
	http = null
	running_http = false


func _exit_tree() -> void:
	stop()


func describe_lines() -> PackedStringArray:
	return PackedStringArray([
		"workbench   panel %s, http %s" % ["ready" if overlay != null else "off", "on" if running_http else "off"],
	])


## Hosts [param wb] on [param c]: its window is a menu overlay and the console gets `workbench`.
static func host_on(c: Node, wb: Node) -> void:
	if wb.get_parent() == null:
		c.add_child(wb)
	var mount := func(panel: Variant) -> void:
		if panel is Control and c.menu != null and c.menu.has_method(&"add_overlay"):
			c.menu.call(&"add_overlay", panel)
	mount.call(wb.get(&"overlay"))
	wb.set(&"typing_fn", func() -> bool:
		for node: Variant in [c.chat, c.console]:
			if node != null and is_instance_valid(node):
				var n: Object = node
				if n.has_method(&"is_typing") and bool(n.call(&"is_typing")):
					return true
				if n.has_method(&"is_open") and bool(n.call(&"is_open")):
					return true
		return false)
	wb.connect(&"panel_built", mount)
	wb.connect(&"open_changed", func(open: bool) -> void:
		if open and c.menu != null and is_instance_valid(c.menu) and c.menu.has_method(&"overlay_opened"):
			c.menu.call(&"overlay_opened"))
	if c.console != null and is_instance_valid(c.console) and ResourceLoader.exists(c.LOCAL_SCRIPT):
		var local: Object = (load(c.LOCAL_SCRIPT) as GDScript).new()
		local.call(&"add_command", &"workbench", "Tuning panel: workbench [open|close|toggle|export|import <folder or zip>|http]", Callable(wb, &"console_command"))
		c.console.call(&"add_source", local)

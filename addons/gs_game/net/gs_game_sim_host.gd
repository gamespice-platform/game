class_name GSGameSimHost
extends Node
## Solo play with the server tick off the client's main thread: a loopback dedicated server in a second process
## ([GSGameSimServer]) that this process starts and joins, only predicting its own player and drawing. The scene tree
## cannot tick on a thread, so a process is the other thread. On by default for the launched game where the platform
## allows it; [method unavailable_reason] says why not, and [method warn_main_thread] logs it. A game extends this.

const CHANNEL := "gs_game.sim_host"
## The user arg that makes a started game the server: the child runs the main scene, which hands over to the game's
## server script. A release export refuses a scene path (and `--path`) on its command line.
const SERVER_FLAG := "--sim_server"
## `--sim_host 0` keeps the server tick in the client, `1` hosts it even when the client is not the launched scene.
const HOST_FLAG := "--sim_host"
const HOST_PROOF := "res://addons/gs_game/net/gs_game_host_proof.gd"
const StartOptions := preload("../runtime/gs_game_start_options.gd")
## How often the boot and the join are looked at.
const POLL_SEC := 0.02
## The boot's source on [GSBusyIndicator], and the layer that puts its panel above the launch cover (128).
const _BUSY_SOURCE := &"sim_host"
const _BUSY_LAYER := 129
const _BUSY_TEXT := "Starting the game server"
## The last boot's seconds: the next boot's progress bar is measured against it.
const _BOOT_FILE := "user://sim_host_boot.txt"

## A suite only: the client gets this in place of the real secret, so it stands for another process on this machine.
static var proof_override := ""
## Test seam: a headless run downloads no maps unless this is set.
static var prepare_headless := false
## Set by a tool before the client loads: 1 on, 0 off, -1 the command line and the default decide.
static var forced := -1
## Extra user args a tool hands the server child (a bench's crowd keeper), after the game's own.
static var extra_args := PackedStringArray()
## Seconds the boot may take (map load included), and the join after it. 0 waits without end.
static var boot_limit_sec := 120.0
static var join_limit_sec := 60.0
## A call to the server child ([method call_server]) and its answer, on the game link.
const CALL_KIND := &"gs_game.host_call"
const REPLY_KIND := &"gs_game.host_reply"

## Seconds a call waits for its answer; a map change may download the map first.
static var call_limit_sec := 120.0
## The host that is up, for a bench's header; null while none is.
static var live: Node = null

## True once the link is playing on the local server.
var up := false
## What proves to the server that this process started it. Never log it.
var proof := ""
var link: GSClientLink = null
var _pid := -1
var _anchor: Node = null
var _ready_path := ""
var _busy: GSBusyIndicator = null
var _busy_made := false
var _busy_layer := 0
var _answers := {}  # call id -> the reply, null while awaited
var _last_call := 0


## The script the child runs as the server, a [GSGameSimServer].
func _server_script() -> String:
	return ""


## The server node's name under the root. RPCs address a node by path, so the client's link sits at the same
## `/root/<anchor>/Server` as the server's own [GSServer].
func _anchor_name() -> String:
	return "GSGameSimServer"


## Engine args for the child beside `--headless` and its log (a profiler's).
func _child_engine_args() -> PackedStringArray:
	return PackedStringArray()


## The child's own log, so a boot failure can say why; its default log is the parent's file.
func _server_log() -> String:
	return "user://logs/sim_server.log"


## Whether this process is the server a hosted game started ([constant SERVER_FLAG]).
static func is_server_child() -> bool:
	return arg(SERVER_FLAG) == "1"


## "" when this solo session should be hosted, else why its server tick stays on the main thread. [param launched]
## says the client is the launched scene: a suite or a tool that drives a client as its child plays in process.
static func unavailable_reason(args: PackedStringArray, launched: bool) -> String:
	if GSPlatform.is_web():
		return "web build: no second process"
	if not GSPlatform.has_threads():
		return "no threads on this platform"
	if OS.has_feature("mobile"):
		return "mobile: a second process cannot be started"
	if GSRegistry.get_service(&"gs_client_link") != null:
		return "the shell already linked a server"
	if forced >= 0:
		return "" if forced == 1 else "forced off by a tool"
	match arg_in(args, HOST_FLAG):
		"1":
			return ""
		"0":
			return "%s 0" % HOST_FLAG
	return "" if launched else "the client is not the launched scene (a suite or tool drives it)"


static func wanted(launched: bool) -> bool:
	return unavailable_reason(OS.get_cmdline_user_args(), launched) == ""


## Says why the solo server tick runs on the main thread. Nothing for a linked client: it has no tick of its own.
static func warn_main_thread(why: String) -> void:
	if GSRegistry.get_service(&"gs_client_link") != null:
		return
	GSLog.warn(CHANNEL, "server tick on the MAIN thread: %s" % why)


## The first thing a hosted client's `_ready` does, on a new host that is not in the tree. True: `_ready` stops here
## (this process is the server child, or the client left the tree while its server booted). Otherwise [member up] says
## whether the server is up; a host that is not up frees itself. The client runs no frame while its server boots.
func run_client(client: Node, user_args: PackedStringArray) -> bool:
	var tree := client.get_tree()
	if is_server_child():
		_set_running(client, false)
		var server: Node = (load(_server_script()) as GDScript).new()
		server.name = _anchor_name()
		tree.root.add_child.call_deferred(server)
		client.queue_free()
		queue_free()
		return true
	var why := unavailable_reason(OS.get_cmdline_user_args(), tree.current_scene == client)
	if why != "":
		warn_main_thread(why)
		queue_free()
		return false
	_set_running(client, false)
	tree.call_group(&"gs_launch_cover", &"hold")
	name = "SimHost"
	client.add_child(self)
	var started: GSResult = await start_server(user_args)
	tree.call_group(&"gs_launch_cover", &"release")
	if not client.is_inside_tree():
		return true
	_set_running(client, true)
	GSLog.result(CHANNEL, "sim host", started)
	if not started.ok:
		queue_free()
	return false


static func _set_running(client: Node, on: bool) -> void:
	client.set_process(on)
	client.set_physics_process(on)
	client.set_process_input(on)
	client.set_process_unhandled_input(on)


## Gives [param platform] the server process's link, or leaves the client to [param force_offline] when
## [param host] is null or not up. Call before the platform enters the tree.
static func link_client(platform: GSGameClient, host: GSGameSimHost, force_offline: bool) -> void:
	var hosted := host != null and host.up
	platform.force_offline = force_offline and not hosted
	if hosted:
		platform.link = host.link
		platform.local_link = true


## The user args the server child takes from this process: those starting with one of [param prefixes], with the value
## that follows one written without `=`.
static func forwarded_args(args: PackedStringArray, prefixes: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for i in args.size():
		var wanted_arg := false
		for prefix: String in prefixes:
			wanted_arg = wanted_arg or args[i].begins_with(prefix)
		if not wanted_arg:
			continue
		out.append(args[i])
		if not args[i].contains("=") and i + 1 < args.size() and not args[i + 1].begins_with("--"):
			out.append(args[i + 1])
	return out


## In the child: the secret of the client that started it; never logged.
static func take_proof() -> String:
	return GSGameHostProof.take()


## A hosted solo's server serves its one player over the game link: no HTTP page, no panel. Does nothing in any
## other process, so a game calls it on every workbench it makes.
static func configure_child_workbench(workbench: GSGameWorkbench) -> void:
	if is_server_child():
		workbench.config = {"enabled": false, "panel": false}


## The stand-ins asked for on the command line (`--bots N`), else [param fallback].
# hot-script: launch time only, reads the command line
static func wanted_bots(fallback: int) -> int:
	var asked := arg("--bots")
	return maxi(asked.to_int(), 0) if asked.is_valid_int() else fallback


## The client end of the remote workbench on [param net]. With the proof that this client started [param host] (null on
## anybody else's server) from the start: a sim host's link is already playing, so the ask goes out during the netcode build.
static func remote_client(net: GSNetManager, host: GSGameSimHost) -> GSGameWorkbenchRemoteClient:
	var remote := GSGameWorkbenchRemoteClient.attach(net)
	if remote != null and host != null:
		remote.proof = host.proof
	return remote


## Starts the server child with the game's [param user_args] (after `--`) and joins it. On a failure the caller plays
## in process and [method warn_main_thread] has the reason.
func start_server(user_args: PackedStringArray) -> GSResult:
	var started: GSResult = await _start(user_args)
	_hide_busy()
	if not started.ok:
		warn_main_thread("the sim host failed: %s" % started.error.message)
	return started


func _start(user_args: PackedStringArray) -> GSResult:
	var script := _server_script()
	if not ResourceLoader.exists(script):  # pack-path: ok (the child runs the built-in project; mounted there is no sim host)
		return GSResult.fail(GSError.CODE_UNSUPPORTED, "the sim server %s is not in this build" % script)
	var port := free_port()
	if port <= 0:
		return GSResult.fail(GSError.CODE_INVALID, "no free loopback port")
	_ready_path = ProjectSettings.globalize_path("user://sim_host_%d.ready" % port)
	if FileAccess.file_exists(_ready_path):
		var _gone := DirAccess.remove_absolute(_ready_path)
	var log_path := ProjectSettings.globalize_path(_server_log())
	var _made := DirAccess.make_dir_recursive_absolute(log_path.get_base_dir())
	await _prepare_maps()
	var args := PackedStringArray(["--headless", "--log-file", log_path]) + _child_engine_args()
	# An editor binary runs whatever project it is pointed at; an export carries its own and refuses `--path`.
	var project := ProjectSettings.globalize_path("res://")
	if project != "" and not OS.has_feature("template"):
		args.append_array(["--path", project])
	args.append_array(["--", SERVER_FLAG, "1", "--port", str(port), "--ready", _ready_path])
	args.append_array(user_args)
	args.append_array(extra_args)
	_spawn(args)
	if _pid <= 0:
		return GSResult.fail(GSError.CODE_INVALID, "the server process did not start")

	var t0 := Time.get_ticks_msec()
	var last_sec := FileAccess.get_file_as_string(_BOOT_FILE).to_float() if FileAccess.file_exists(_BOOT_FILE) else 0.0
	_show_busy()
	while not FileAccess.file_exists(_ready_path) and not _late(t0, boot_limit_sec):
		_report_boot((Time.get_ticks_msec() - t0) / 1000.0, last_sec)
		if not OS.is_process_running(_pid):
			var why := _exit_reason(log_path)
			_pid = -1
			return GSResult.fail(GSError.CODE_INVALID, "the server process exited while booting (%s)" % why)
		await get_tree().create_timer(POLL_SEC).timeout
	if not FileAccess.file_exists(_ready_path):
		stop()
		return GSResult.fail(GSError.CODE_INVALID, "the server did not come up in %.0f s (log %s)" % [boot_limit_sec, log_path])
	var boot_sec := (Time.get_ticks_msec() - t0) / 1000.0
	var keep := FileAccess.open(_BOOT_FILE, FileAccess.WRITE)
	if keep != null:
		var _stored := keep.store_string("%.1f" % boot_sec)
		keep.close()
	_busy.update(_BUSY_SOURCE, -1.0, "Joining the game server")

	link = GSClientLink.new()
	link.name = "Server"
	link.transport_preference = "udp"
	_anchor = Node.new()
	_anchor.name = _anchor_name()
	get_tree().root.add_child(_anchor)
	_anchor.add_child(link)
	link.envelope.register(REPLY_KIND, _on_reply)
	link.envelope.register(CALL_KIND)
	var asked: GSResult = await link.connect_to_server("127.0.0.1:%d" % port)
	if not asked.ok:
		stop()
		return asked
	t0 = Time.get_ticks_msec()
	while not link.is_playing() and not _late(t0, join_limit_sec):
		await get_tree().create_timer(POLL_SEC).timeout
	if not link.is_playing():
		stop()
		return GSResult.fail(GSError.CODE_INVALID, "never joined the local server in %.0f s" % join_limit_sec)
	up = true
	live = self
	GSLog.info(CHANNEL, "server tick in its own process (pid %d), %.1f s to boot" % [_pid, boot_sec])
	return GSResult.success({"port": port, "pid": _pid, "boot_sec": boot_sec})


## The server process only mounts what is already on disk, so this one lists and downloads first: what an earlier run
## kept, and the start map. Both go under the root, so the client adopts them even when the server fails to start and
## this node is freed.
func _prepare_maps() -> void:
	if GSGameMapPacks.declared_packs().is_empty() or (DisplayServer.get_name() == "headless" and not prepare_headless):
		return
	var want := StartOptions.start_map()
	var packs := GSRegistry.get_service(GSGameMapPacks.SERVICE) as GSGameMapPacks
	if packs == null:
		await get_tree().process_frame  # The root refuses children while the scene is still entering.
		var cloud := GSGameStandaloneContent.install(get_tree().root)
		if cloud != null:
			cloud.set_meta(GSGameStandaloneContent.META_ADOPT, true)
		packs = GSGameMapPacks.install(get_tree().root)
		if packs == null:
			return  # A shell serves maps, or this build has no content client.
		packs.defer_question = true
		packs.start_map = want
	if not await packs.wait_mounted():
		GSLog.warn(CHANNEL, "the maps are still mounting; the server starts with what it can")
	if want != &"" and not packs.has_map(String(want)):
		var _got: GSResult = await packs.fetch_map(want)


## Whether [param link_of] is the link to a server this process started: its client plays solo, whatever the link says.
static func owns(link_of: Object) -> bool:
	return link_of != null and live != null and live.get(&"link") == link_of


## Has the server child run [param op] ([code]GSGameSimServer._run_call[/code]): the value is what it answered.
func call_server(op: String, args: Dictionary = {}) -> GSResult:
	if not up or link == null:
		return GSResult.fail(GSError.CODE_STATE, "no server process is up")
	_last_call += 1
	var id := _last_call
	_answers[id] = null
	if not link.send_kind(CALL_KIND, {"id": id, "proof": proof, "op": op, "args": args}):
		var _unsent := _answers.erase(id)
		return GSResult.fail(GSError.CODE_STATE, "the server process takes no calls")
	var t0 := Time.get_ticks_msec()
	while _answers.get(id) == null and up and is_inside_tree() and not _late(t0, call_limit_sec):
		await get_tree().create_timer(POLL_SEC).timeout
	var answer: Variant = _answers.get(id)
	var _done := _answers.erase(id)
	if not (answer is Dictionary):
		return GSResult.fail(GSError.CODE_STATE, "the server process did not answer %s" % op)
	var reply: Dictionary = answer
	if not bool(reply.get("ok", false)):
		return GSResult.fail(GSError.CODE_INVALID, str(reply.get("why", "refused")))
	return GSResult.success(reply.get("value"))


func _on_reply(_peer_id: int, payload: Dictionary) -> void:
	var id := int(payload.get("id", 0))
	if _answers.has(id):
		_answers[id] = payload


## The bottom-right bar for the boot: the wait is tens of seconds on a slow box, and the client has no loading screen yet.
func _show_busy() -> void:
	_busy = GSBusyIndicator.current()
	_busy_made = _busy == null
	if _busy_made:
		_busy = GSBusyIndicator.new()
		add_child(_busy)
	_busy_layer = _busy.layer
	_busy.layer = _BUSY_LAYER
	_busy.begin(_BUSY_SOURCE, _BUSY_TEXT)


## Against [param last_sec], the previous boot; past it, or on the first boot, the bar runs without a fraction.
func _report_boot(elapsed_sec: float, last_sec: float) -> void:
	var fraction := elapsed_sec / last_sec if last_sec > 0.0 and elapsed_sec < last_sec else -1.0
	_busy.update(_BUSY_SOURCE, fraction, _BUSY_TEXT, "%d s" % int(elapsed_sec))


## Gone at once, not in a tail: the client builds its own loading gate next, which would take one made here for its own.
func _hide_busy() -> void:
	if _busy == null or not is_instance_valid(_busy):
		return
	_busy.end(_BUSY_SOURCE)
	_busy.layer = _busy_layer
	if _busy_made:
		remove_child(_busy)
		_busy.queue_free()
	_busy = null


## Starts the process with a secret only it and this process know, so the player may edit its workbench and maps. A map
## the solo host asked this process for is put in the start options the child inherits: it has no solo host to ask.
func _spawn(args: PackedStringArray) -> void:
	var was := OS.get_environment(StartOptions.ENV)
	var map := String(StartOptions.start_map())
	if map != "" and map != str(StartOptions.read().get("map", "")):
		StartOptions.publish(map, String(StartOptions.start_mode()), StartOptions.values(), StartOptions.changed_keys().keys())
	var made := GSGameHostProof.start_process(OS.get_executable_path(), args)
	if was == "":
		StartOptions.clear()
	else:
		OS.set_environment(StartOptions.ENV, was)
	_pid = int(made["pid"])
	proof = str(made["proof"]) if proof_override == "" else proof_override


static func _late(t0_msec: int, limit_sec: float) -> bool:
	return limit_sec > 0.0 and Time.get_ticks_msec() - t0_msec >= int(limit_sec * 1000.0)


## Ends the server process and drops the link; safe to call twice.
func stop() -> void:
	up = false
	if live == self:
		live = null
	if link != null and is_instance_valid(link):
		# On quit this runs from _exit_tree after the link has left the tree, where its `multiplayer` is null.
		if link.is_inside_tree() and link.is_playing():
			link.disconnect_from_server("done")
	link = null
	if _anchor != null and is_instance_valid(_anchor):
		_anchor.queue_free()
	_anchor = null
	if _pid > 0:
		var _killed := OS.kill(_pid)
		_pid = -1
	if _ready_path != "" and FileAccess.file_exists(_ready_path):
		var _gone := DirAccess.remove_absolute(_ready_path)


func _exit_tree() -> void:
	stop()


## Why the child ended: its exit code and the last error lines of its log.
func _exit_reason(log_path: String) -> String:
	var parts := PackedStringArray(["exit %d" % OS.get_process_exit_code(_pid)])
	var text := FileAccess.get_file_as_string(log_path)
	if text == "":
		parts.append("no log at %s" % log_path)
		return "; ".join(parts)
	var errors := PackedStringArray()
	for line in text.split("\n", false):
		if line.begins_with("ERROR") or line.begins_with("SCRIPT ERROR") or line.contains("Parse Error") or line.contains("sim server:"):
			errors.append(line.strip_edges())
	if errors.is_empty():
		var lines := text.strip_edges().split("\n", false)
		errors = lines.slice(maxi(lines.size() - 3, 0))
	parts.append_array(errors.slice(maxi(errors.size() - 3, 0)))
	parts.append("log %s" % log_path)
	return "; ".join(parts)


## A port free for both of the server's sockets (TCP and UDP): asked of the OS, then released for the child.
static func free_port() -> int:
	for _attempt in 8:
		var tcp := TCPServer.new()
		if tcp.listen(0, "127.0.0.1") != OK:
			continue
		var port := tcp.get_local_port()
		tcp.stop()
		var udp := PacketPeerUDP.new()
		var bound := udp.bind(port, "127.0.0.1") == OK
		udp.close()
		if bound:
			return port
	return 0


## The value of [param flag] on this process's command line (`--flag value` or `--flag=value`), or "".
static func arg(flag: String) -> String:
	return arg_in(OS.get_cmdline_user_args(), flag)


static func arg_in(args: PackedStringArray, flag: String) -> String:
	for i in args.size():
		if args[i] == flag:
			return args[i + 1] if i + 1 < args.size() else ""
		if args[i].begins_with(flag + "="):
			return args[i].trim_prefix(flag + "=")
	return ""

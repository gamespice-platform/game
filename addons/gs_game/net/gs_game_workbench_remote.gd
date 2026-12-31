class_name GSGameWorkbenchRemote
extends GSSimWorkbenchRemote

## The server half of the remote workbench: an admin's client edits profiles on a running server. In hosted solo the client that started this process proves it with [member owner_proof] and needs neither the switch nor an account.
## Everybody else is checked on the server on every request, in this order: switched on (`sv_workbench_remote`), a known identity (a guest is never an admin), size, rate, then the flag the op needs, held now (so a revoked admin is refused on the next edit).
## Only then does [member api] see it, as the actor `remote:<uid>`, and the api's own permit asks [method permit_actor] again. A refusal is a WARN with the uid; an applied edit is an INFO audit line with old and new.

const CHANNEL := "game.workbench"
const NET_META := &"gs_workbench_remote"
const CVAR := "sv_workbench_remote"
const ACTOR_PREFIX := "remote:"
## The uid of a client that proved it started this server ([GSGameHostProof]); an account can never have it.
const OWNER_UID := "@host"
const READ_OPS := ["list", "get"]

## The [GSWorkbenchApi] (duck-typed: `handle`, `read_flag`, and its runtime's `edit_flag` / `save_flag`).
var api: RefCounted = null
## func() -> bool: remote editing is switched on. Unset means off.
var enabled_fn: Callable = Callable()
## func(peer_id: int) -> String: the player's account uid, "" for a guest.
var uid_fn: Callable = Callable()
## func(uid: String, flag: String) -> bool: whether that account holds the flag now.
var permit_uid_fn: Callable = Callable()
## func(peer_id: int) -> bool: the peer is still connected; revoked on leave.
var connected_fn: Callable = Callable()
## func(peer_id: int) -> int: an id of the peer's session, so a proof ends with the session that gave it.
var session_fn: Callable = Callable()
## The secret this server was started with ([method GSGameHostProof.take]). Whoever sends it holds every workbench flag. "" (a dedicated server) disables this.
var owner_proof: String = ""
## Largest request text accepted, in bytes.
var max_bytes: int = 4096
## kind -> extra flag a remote admin needs for that kind (the admin-only server settings).
var kind_flags: Dictionary = {}
## The admin action table ([GSGameAdminActions]); null leaves op "action" refused.
var actions: GSGameAdminActions = null
## func() -> {players, maps, current}: the match, for op "feed" (the panel's Players and Match pages); unset refuses it.
var feed_fn: Callable = Callable()
## func(peer_id: int, verb: String, args: PackedStringArray) -> {ok, lines, ...}: the server's navigation
## (GSNpcNavTools.run), for op "nav"; unset refuses it.
var nav_fn: Callable = Callable()
## The flag op "nav" needs.
var nav_flag: String = "changemap"
## Reply lines sent at most, so a long list still fits one frame.
const NAV_LINES := 40
var limiter := GSRateLimiter.new(4.0, 8.0)
## Milliseconds; replaced by a suite.
var now_fn: Callable = Callable(Time, &"get_ticks_msec")

var _bound_server: Object = null
var _enabled_cv: Object = null
var _net: GSNetManager = null
var _factory: Script = GSGameWorkbenchMessage
var _log_script: Script = GSLog
## peer -> last access notice sent (flags string), for peers that asked.
var _known: Dictionary = {}
var _last_sweep := 0
## peer -> session id, for peers that proved they started this server.
var _owners: Dictionary = {}


## Registers the message on [param net], answers it, and stores the result as [constant NET_META]. Call before the schema seals.
static func serve(net: GSNetManager, wb_api: RefCounted = null) -> GSResult:
	var made := GSGameWorkbenchMessage.register(net)
	if not made.ok:
		return made
	# The server's end of the map layer, for a game without GSGameNetcode; it opens a map when told to.
	var _layers := GSGameMapLayers.attach(net)
	var remote := GSGameWorkbenchRemote.new()
	remote._net = net
	remote.api = wb_api
	var _on := net.messages.on(GSGameWorkbenchMessage.NAME, remote._on_message)
	net.set_meta(NET_META, remote)
	return GSResult.success(remote)


## Reads the admin manager and sessions of [param server] (a GSServer) and the `sv_workbench_remote` cvar.
func bind_server(server: Object) -> void:
	if server == null:
		return
	_bound_server = server
	var console: Variant = server.get("console")
	if console is GSConsole:
		ensure_cvar(console)
		_enabled_cv = (console as GSConsole).find_cvar(CVAR)


static func ensure_cvar(console: GSConsole) -> void:
	if console.find_cvar(CVAR) == null:
		var _cv := console.cvar(CVAR, "1", "Let flagged admins edit profiles from a connected client (0 off, 1 on). Admin flags still gate every request", GSConVar.FLAG_ARCHIVE).with_range(0, 1)


static func of(net: GSNetManager) -> GSGameWorkbenchRemote:
	var found: Variant = net.get_meta(NET_META, null) if net != null else null
	return found as GSGameWorkbenchRemote

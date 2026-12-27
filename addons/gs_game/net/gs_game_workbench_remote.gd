class_name GSGameWorkbenchRemote
extends RefCounted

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

var _net: GSNetManager = null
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
	var console: Variant = server.get("console")
	if console is GSConsole:
		ensure_cvar(console)
		var cv := (console as GSConsole).find_cvar(CVAR)
		enabled_fn = func() -> bool: return cv != null and cv.get_bool()
	uid_fn = func(peer: int) -> String:
		var session: Object = server.call(&"session_of", peer)
		return str(session.call(&"uid")) if session != null else ""
	connected_fn = func(peer: int) -> bool: return server.call(&"session_of", peer) != null
	session_fn = func(peer: int) -> int:
		var session: Object = server.call(&"session_of", peer)
		return session.get_instance_id() if session != null else 0
	permit_uid_fn = func(uid: String, flag: String) -> bool:
		var admins: Object = server.get("admins")
		return admins != null and bool(admins.call(&"uid_has_permission", uid, flag))


static func ensure_cvar(console: GSConsole) -> void:
	if console.find_cvar(CVAR) == null:
		var _cv := console.cvar(CVAR, "1", "Let flagged admins edit profiles from a connected client (0 off, 1 on). Admin flags still gate every request", GSConVar.FLAG_ARCHIVE).with_range(0, 1)


static func of(net: GSNetManager) -> GSGameWorkbenchRemote:
	var found: Variant = net.get_meta(NET_META, null) if net != null else null
	return found as GSGameWorkbenchRemote


## Whether the actor [param actor] (made here) holds [param flag] right now.
func permit_actor(actor: Variant, flag: String) -> bool:
	if not (actor is String) or not (actor as String).begins_with(ACTOR_PREFIX):
		return false
	return _held(String(actor).substr(ACTOR_PREFIX.length()), flag)


## The flags [param uid] holds among those the workbench uses, comma separated; "" for none or when remote editing is off.
func flags_of(uid: String) -> String:
	if uid.is_empty() or (uid != OWNER_UID and not _on()):
		return ""
	var held := PackedStringArray()
	for f in _flag_names():
		if _held(uid, f) and not held.has(f):
			held.append(f)
	return ",".join(held)


func forget(peer_id: int) -> void:
	_known.erase(peer_id)
	_owners.erase(peer_id)


## Tells [param peer] again where it stands, if it asked. For a game whose link holds back sends until a peer is ready:
## the answer to an ask that came first was dropped there. Call when the peer is ready.
func peer_ready(peer: int) -> void:
	if _known.has(peer):
		_tell_access(peer)


## Whether [param peer] proved it started this server, in the session it still has.
func is_owner(peer: int) -> bool:
	if not _owners.has(peer):
		return false
	if _session(peer) != int(_owners[peer]):
		_owners.erase(peer)
		return false
	return true


func _session(peer: int) -> int:
	if connected_fn.is_valid() and not bool(connected_fn.call(peer)):
		return 0
	return int(session_fn.call(peer)) if session_fn.is_valid() else peer


## Checks the proof sent with an ask. Says nothing about the secret, right or wrong.
func _claim(peer: int, given: String) -> void:
	if is_owner(peer):
		return
	var session := _session(peer)
	if session == 0 or not limiter.allow(peer) or not GSGameHostProof.matches(owner_proof, given):
		GSLog.warn(CHANNEL, "host proof refused", {"peer": peer})
		return
	_owners[peer] = session
	# An import is one write per spawn point; the host's own is not cut off (gs-workbench without the field keeps its limit).
	var exempt: Variant = api.get(&"write_exempt") if api != null else null
	if exempt is Dictionary:
		exempt[ACTOR_PREFIX + OWNER_UID] = true
	GSLog.info(CHANNEL, "the player who started this server has the workbench", {"peer": peer})


## Re-checks every peer that asked and tells those whose access changed: a revoked flag closes the panel. Call about once a second.
func poll() -> void:
	var now := int(now_fn.call())
	if now - _last_sweep < 1000:
		return
	_last_sweep = now
	for peer: int in _known.keys():
		if connected_fn.is_valid() and not bool(connected_fn.call(peer)):
			forget(peer)
		elif flags_text(peer) != _known[peer]:
			_tell_access(peer)


func flags_text(peer: int) -> String:
	return flags_of(_uid(peer))


## Handles one decoded frame; also the entry point of a suite.
func handle_message(m: GSGameWorkbenchMessage) -> void:
	var peer := m.sender_peer_id
	if peer <= 0:
		return
	match m.kind:
		GSGameWorkbenchMessage.KIND_ASK:
			if not owner_proof.is_empty() and not m.text.is_empty():
				_claim(peer, m.text)
			_tell_access(peer)
		GSGameWorkbenchMessage.KIND_REQUEST:
			_reply(peer, m.seq, _serve_request(peer, m.text))


func _on_message(message: GSNetMessage) -> void:
	var m := message as GSGameWorkbenchMessage
	if m != null:
		handle_message(m)


func _serve_request(peer: int, text: String) -> GSResult:
	var uid := _uid(peer)
	var owner := uid == OWNER_UID
	if not owner and not _on():
		return _refuse(peer, uid, "remote editing is off", "off")
	if uid.is_empty() or (connected_fn.is_valid() and not bool(connected_fn.call(peer))):
		return _refuse(peer, uid, "not an identified player", "no identity")
	if not owner and text.to_utf8_buffer().size() > max_bytes:
		return _refuse(peer, uid, "request too large", "too large")
	if not owner and not limiter.allow(peer):
		return _refuse(peer, uid, "too many requests", "rate limited")
	var json := JSON.new()
	var parsed: Variant = json.data if json.parse(text) == OK else null
	if not (parsed is Dictionary):
		return GSResult.fail(GSError.CODE_INVALID, "request must be a JSON object")
	var req: Dictionary = parsed
	var op := str(req.get("op", ""))
	if op == "action":
		return _serve_action(peer, uid, req)
	if op == "feed":
		return _serve_feed(peer, uid, req)
	if op == "nav":
		return _serve_nav(peer, uid, req)
	var flag := _flag_for(op)
	var kind_flag := str(kind_flags.get(str(req.get("kind", "")), ""))
	if not kind_flag.is_empty() and op != "list" and not _held(uid, kind_flag):
		return _refuse(peer, uid, "needs '%s'" % kind_flag, "no kind flag", {"op": op, "flag": kind_flag, "kind": str(req.get("kind", ""))})
	if not _held(uid, flag):
		return _refuse(peer, uid, "needs '%s'" % flag, "no flag", {"op": op, "flag": flag, "kind": str(req.get("kind", "")), "id": str(req.get("id", ""))})
	if api == null:
		return GSResult.fail(GSError.CODE_STATE, "no workbench api")
	var before: Variant = _peek(uid, req)
	var res: GSResult = api.call(&"handle", ACTOR_PREFIX + uid, req)
	if not READ_OPS.has(op):
		GSLog.info(CHANNEL, "workbench edit", {"uid": uid, "peer": peer, "op": op, "kind": str(req.get("kind", "")), "id": str(req.get("id", "")),
			"key": str(req.get("key", "")), "old": str(before), "new": str(req.get("value")), "ok": res.ok, "error": "" if res.ok else res.error.message})
	return res


## Op "action": {"op": "action", "id": "kick", "args": {...}} runs a row of [member actions]; {"op": "action", "id": ""} lists the rows this uid may use.
func _serve_action(peer: int, uid: String, req: Dictionary) -> GSResult:
	if actions == null:
		return GSResult.fail(GSError.CODE_STATE, "no admin actions on this server")
	var held := func(flag: String) -> bool: return _held(uid, flag)
	var id := str(req.get("id", ""))
	if id.is_empty():
		return GSResult.success(actions.list(held))
	var args: Variant = req.get("args", {})
	var res := actions.run(id, args if args is Dictionary else {}, held, "%s(peer %d)" % [uid, peer])
	if not res.ok and res.code() == GSError.CODE_FORBIDDEN:
		return _refuse(peer, uid, res.error.message, "no flag", {"op": "action", "action": id})
	return res


## Op "feed": {"op": "feed", "from": 0} pages the players and maps this uid's flags let them act on.
func _serve_feed(peer: int, uid: String, req: Dictionary) -> GSResult:
	if not feed_fn.is_valid():
		return GSResult.fail(GSError.CODE_STATE, "no match feed on this server")
	var held := func(flag: String) -> bool: return _held(uid, flag)
	if flags_of(uid).is_empty() and not (held.call("kick") or held.call("ban") or held.call("changemap")):
		return _refuse(peer, uid, "needs an admin flag", "no flag", {"op": "feed"})
	return GSResult.success(preload("res://addons/gs_game/runtime/gs_game_workbench_feed.gd").page(feed_fn.call(), held, int(req.get("from", 0))))


## Op "nav": {"op": "nav", "verb": "check", "args": ["here"]} runs one command of the server's navigation.
func _serve_nav(peer: int, uid: String, req: Dictionary) -> GSResult:
	if not nav_fn.is_valid():
		return GSResult.fail(GSError.CODE_STATE, "no navigation tools on this server")
	var verb := str(req.get("verb", ""))
	if not _held(uid, nav_flag):
		return _refuse(peer, uid, "needs '%s'" % nav_flag, "no flag", {"op": "nav", "verb": verb})
	var raw: Variant = req.get("args", [])
	var args := PackedStringArray()
	if raw is Array:
		for a: Variant in raw:
			args.append(str(a))
	var got: Dictionary = nav_fn.call(peer, verb, args)
	var lines: PackedStringArray = got.get("lines", PackedStringArray())
	if lines.size() > NAV_LINES:
		var more := lines.size() - NAV_LINES
		lines = lines.slice(0, NAV_LINES)
		lines.append("... %d more line(s)" % more)
		got["lines"] = lines
	if verb != "window" and verb != "info":
		GSLog.info(CHANNEL, "navigation command", {"uid": uid, "peer": peer, "verb": verb, "args": " ".join(args), "ok": got.get("ok", false)})
	return GSResult.success(got)


func _refuse(peer: int, uid: String, why: String, tag: String, extra: Dictionary = {}) -> GSResult:
	var fields := {"uid": uid, "peer": peer, "why": tag}
	fields.merge(extra)
	GSLog.warn(CHANNEL, "workbench request refused", fields)
	return GSResult.fail(GSError.CODE_FORBIDDEN, why)


## Whether [param peer] may do [param op] ("get", "set" or "save") here; the map layer asks this for its own frames.
func permits_peer(peer: int, op: String) -> bool:
	return peer > 0 and _held(_uid(peer), _flag_for(op))


func _flag_for(op: String) -> String:
	if READ_OPS.has(op):
		return str(api.get("read_flag")) if api != null else "cvar"
	var runtime: Object = api.get("runtime") if api != null else null
	var saves: bool = op == "save"
	if runtime != null:
		return str(runtime.get("save_flag" if saves else "edit_flag"))
	return "root" if saves else "cvar"


func _flag_names() -> PackedStringArray:
	return PackedStringArray([_flag_for("get"), _flag_for("set"), _flag_for("save")])


func _on() -> bool:
	return enabled_fn.is_valid() and bool(enabled_fn.call())


func _uid(peer: int) -> String:
	if is_owner(peer):
		return OWNER_UID
	var uid := str(uid_fn.call(peer)) if uid_fn.is_valid() else ""
	return "" if uid == OWNER_UID else uid


func _has_owner() -> bool:
	for peer: int in _owners.keys():
		if is_owner(peer):
			return true
	return false


func _held(uid: String, flag: String) -> bool:
	if uid == OWNER_UID:
		return _has_owner()
	return _on() and not uid.is_empty() and permit_uid_fn.is_valid() and bool(permit_uid_fn.call(uid, flag))


## The value a `set` is about to overwrite (the profile as it reads now); null when it cannot say.
func _peek(uid: String, req: Dictionary) -> Variant:
	if str(req.get("op", "")) != "set" or api == null:
		return null
	var got: GSResult = api.call(&"handle", ACTOR_PREFIX + uid, {"op": "get", "kind": req.get("kind", ""), "id": req.get("id", "")})
	if got == null or not got.ok or not (got.value is Dictionary):
		return null
	var node: Variant = (got.value as Dictionary).get("values", {}).duplicate()
	node["extra"] = (got.value as Dictionary).get("extra", {})
	for part in str(req.get("key", "")).split("."):
		if not (node is Dictionary) or not (node as Dictionary).has(part):
			return null
		node = node[part]
	return node


func _tell_access(peer: int) -> void:
	var flags := flags_text(peer)
	_known[peer] = flags
	var out := GSGameWorkbenchMessage.new()
	out.kind = GSGameWorkbenchMessage.KIND_ACCESS
	out.allowed = not flags.is_empty()
	out.flags = flags
	out.text = GSGameWorkbenchMessage.OWNER if is_owner(peer) else ""
	_send(out, peer)


func _reply(peer: int, seq: int, res: GSResult) -> void:
	var out := GSGameWorkbenchMessage.new()
	out.kind = GSGameWorkbenchMessage.KIND_REPLY
	out.seq = seq
	out.text = JSON.stringify(_wire(res))
	_send(out, peer)


static func _wire(res: GSResult) -> Dictionary:
	if res.ok:
		return {"ok": true, "value": res.value}
	return {"ok": false, "error": {"code": res.error.code, "message": res.error.message}}


func _send(out: GSGameWorkbenchMessage, peer: int) -> void:
	if _net == null:
		return
	var sent := _net.send(out, peer)
	if not sent.ok:
		GSLog.warn(CHANNEL, "workbench frame not sent", {"peer": peer, "why": sent.error.message})

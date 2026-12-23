class_name GSGameAvatarLoadouts
extends Node

## The server's copy of every player's equipped emotes, poses and gestures, read from the backbone
## with its own credential and told to every client; a client is never believed about its own.
## Read once per join ([method add_peer]); without an answer a player has the starter set.

const CHANNEL := "game.avatar_loadout"
const PeerMessage := preload("gs_game_avatar_peer_message.gd")
const ModelMessage := preload("gs_game_avatar_model_message.gd")

## The scoped key's shape (GameSpice User Avatar's GSAvatarKey), checked before it reaches a URL.
const _KEY_RE := "^[A-Za-z0-9_-]{8,128}$"
const _CONTENT_RE := "^action/[1-9][0-9]{0,9}/[1-9][0-9]{0,9}$"
const _MODEL_RE := "^avatar/[1-9][0-9]{0,9}/[1-9][0-9]{0,9}$"
const _WEARABLE_RE := "^wearable/[1-9][0-9]{0,9}/[1-9][0-9]{0,9}$"

## Built-in ids by wire kind (0 emote, 1 pose, 2 gesture): the site's BUILTIN_AVATAR_ACTIONS.
const STARTER_KINDS := {
	"cheer": 0, "dance": 0, "clap": 0, "bow": 0,
	"sit": 1, "salute": 1, "arms_crossed": 1, "hands_on_hips": 1,
	"wave": 2, "point": 2, "thumbs_up": 2, "nod": 2, "shrug": 2,
}
const STARTER_LOOPS: PackedStringArray = ["dance", "clap", "sit", "salute", "arms_crossed", "hands_on_hips"]

## The key [method parse_wearables] reads from the read's actions object.
const WEARABLES_KEY := "WEARABLES"

## The key [method parse_model] reads from it: the backbone's `model` row.
const MODEL_KEY := "MODEL"

## A client's [GSGameAvatarLoadoutAsk] is answered at most this often per peer.
const ASK_MIN_SEC := 2.0

## Most equipped actions per kind this server accepts; 0 = unlimited (the site enforces
## play.avatar.maxActionsEquipped). Over it, [method parse] refuses the whole read (null) and logs; no trimming.
static var max_per_kind: int = 0

## Reads in flight at once; the rest wait in a queue of at most [constant MAX_QUEUE].
var max_concurrent: int = 2
const MAX_QUEUE := 128

## A peer is read again ([method refresh]) at most this often.
var refresh_min_sec: float = 30.0

## Every player is read again this often, so a re-equip on the site reaches the game without a
## rejoin; 0 turns it off. Never faster than [member refresh_min_sec].
var auto_refresh_sec: float = 60.0

## The GameSpice Server whose sessions hold the identities; the key is the `scoped_key` claim.
var server: Object = null
var net: GSNetManager = null
var relay: RefCounted = null

## Overrides of the credential found as the registry's `gs_backbone_client`.
var base_url: String = ""
var token: String = ""

## func(peer_id: int) -> String: the player's backbone key, "" for none. Default: the session's claim.
var key_fn: Callable = Callable()

## func(key: String) -> GSResult (may await): the avatar read's `actions`, or null. Default: HTTP.
var fetch_fn: Callable = Callable()

## func(peer_id: int) -> int: the player's session userid, 0 for none. Default: the server's session.
var userid_fn: Callable = Callable()

## Milliseconds; replaced by a suite.
var now_fn: Callable = Callable(Time, &"get_ticks_msec")

var reads: int = 0
var refused: int = 0

var _loadouts: Dictionary = {}
## peer id -> the wearable content ids they have equipped.
var _wearing: Dictionary = {}
## peer id -> the content id of the uploaded model they wear.
var _models: Dictionary = {}
var _peers: Dictionary = {}
var _gen: Dictionary = {}
var _read_at: Dictionary = {}
var _queue: Array[int] = []
var _in_flight := 0
var _http: GSHttp = null
var _idle := 0.0
## How often the relay looks for players who walked out of a looping action.
const MOVED_CHECK_SEC := 0.25
var _moved_wait := 0.0
var _asked_at: Dictionary = {}
static var _key_re: RegEx = null
static var _content_re: RegEx = null
static var _wearable_re: RegEx = null
static var _model_re: RegEx = null


func _process(delta: float) -> void:
	_moved_wait -= delta
	if _moved_wait <= 0.0:
		_moved_wait = MOVED_CHECK_SEC
		if relay != null and relay.has_method(&"drop_moved"):  # perf-lint: allow dynamic_call four times a second
			relay.call(&"drop_moved")  # perf-lint: allow dynamic_call four times a second
	if auto_refresh_sec <= 0.0 or _peers.is_empty():
		return
	_idle += delta
	if _idle < auto_refresh_sec:
		return
	_idle = 0.0
	for peer: int in _peers:
		var _q := refresh(peer)


## The roster's join: tell [param peer_id] everyone's loadout, then read theirs.
func add_peer(peer_id: int) -> void:
	_peers[peer_id] = true
	_gen[peer_id] = int(_gen.get(peer_id, 0)) + 1
	# Who is who goes first: a client needs it to find the figure a loadout or action is for.
	for other: int in _peers:
		if other != peer_id:
			tell_peer(other, peer_id)
	tell_peer(peer_id)
	for other: int in _loadouts:
		if other != peer_id:
			_send(other, _loadouts[other], peer_id)
	for other: int in _models:
		if other != peer_id:
			_send_model(other, peer_id)
	_tell_playing(peer_id)
	var _q := refresh(peer_id, true)


## A client's ask: tells [param peer_id] every loadout already read, its own included. False when
## they are not in the game or asked less than [constant ASK_MIN_SEC] ago.
func answer(peer_id: int) -> bool:
	if not _peers.has(peer_id):
		return false
	var now := int(now_fn.call())
	if _asked_at.has(peer_id) and now - int(_asked_at[peer_id]) < int(ASK_MIN_SEC * 1000.0):
		return false
	_asked_at[peer_id] = now
	for other: int in _peers:
		tell_peer(other, peer_id)
	for other: int in _loadouts:
		_send(other, _loadouts[other], peer_id)
	for other: int in _models:
		_send_model(other, peer_id)
	_tell_playing(peer_id)
	return true


## Last, so the client knows who the peer is and which clip an upload is.
func _tell_playing(peer_id: int) -> void:
	if relay != null and relay.has_method(&"tell_playing"):
		relay.call(&"tell_playing", peer_id)


## The roster's leave: forget them, and tell everybody to.
func remove_peer(peer_id: int) -> void:
	_peers.erase(peer_id)
	_asked_at.erase(peer_id)
	_gen[peer_id] = int(_gen.get(peer_id, 0)) + 1
	_read_at.erase(peer_id)
	_queue.erase(peer_id)
	if relay != null and relay.has_method(&"forget"):
		relay.call(&"forget", peer_id)
	var _w := _wearing.erase(peer_id)
	if _loadouts.erase(peer_id):
		_send(peer_id, [], 0)
	if _models.erase(peer_id):
		_send_model(peer_id, 0)
	tell_peer(peer_id, 0, 0)


## Tells [param to_peer] (0: every player) which session [param actor] is. [param userid] -1 reads
## it from the server (nothing is sent when unknown); 0 makes them forget the peer.
func tell_peer(actor: int, to_peer: int = 0, userid: int = -1) -> void:
	if net == null:
		return
	var m := PeerMessage.new()
	m.actor = actor
	m.userid = userid if userid >= 0 else _userid_of(actor)
	if userid < 0 and m.userid <= 0:
		return
	var targets: Array = [to_peer] if to_peer > 0 else _peers.keys()
	for p: int in targets:
		if not net.messages.peer_has(p, PeerMessage.NAME):
			continue
		var sent := net.send(m, p)
		if not sent.ok:
			GSLog.debug(CHANNEL, "peer identity not sent", {"to": p, "why": sent.error.message})


func _userid_of(peer_id: int) -> int:
	if userid_fn.is_valid():
		return int(userid_fn.call(peer_id))
	if server == null or not server.has_method(&"session_of"):
		return 0
	var session: Object = server.call(&"session_of", peer_id)
	var id: Variant = session.get("userid") if session != null else null
	return int(id) if id is int else 0


## Reads [param peer_id]'s loadout again (they changed it on the site). False when refused: not
## in the game, read less than [member refresh_min_sec] ago, or the queue is full.
func refresh(peer_id: int, joining: bool = false) -> bool:
	if not _peers.has(peer_id) or _queue.has(peer_id):
		return false
	var now := int(now_fn.call())
	if not joining and _read_at.has(peer_id) and now - int(_read_at[peer_id]) < int(refresh_min_sec * 1000.0):
		return false
	if _queue.size() >= MAX_QUEUE:
		GSLog.warn(CHANNEL, "loadout queue full; starter set", {"peer": peer_id})
		return false
	_read_at[peer_id] = now
	_queue.append(peer_id)
	_pump()
	return true


## The ids [param peer_id] may play, or null when nothing was read (the starter set).
func ids_for(peer_id: int) -> Variant:
	if not _loadouts.has(peer_id):
		return null
	var out: Array = []
	for e: Dictionary in _loadouts[peer_id]:
		out.append(e["id"])
	return out


## The entry for [param id] in [param peer_id]'s loadout, or empty.
func entry_for(peer_id: int, id: String) -> Dictionary:
	for e: Dictionary in _loadouts.get(peer_id, []):
		if e["id"] == id:
			return e
	return {}


## The equipped wearables' content ids from the read (`WEARABLES`, the backbone's `wearables` rows): well-formed
## `wearable/<id>/<version>` only, one per slot, at most [constant GSGameAvatarLoadoutMessage.MAX_WEARABLES].
static func parse_wearables(actions: Variant) -> PackedStringArray:
	var out := PackedStringArray()
	var rows: Variant = (actions as Dictionary).get(WEARABLES_KEY) if actions is Dictionary else null
	if not rows is Array:
		return out
	if _wearable_re == null:
		_wearable_re = RegEx.create_from_string(_WEARABLE_RE)
	var slots := {}
	for row: Variant in rows:
		if not row is Dictionary or not (row as Dictionary).get("contentId") is String:
			continue
		var id: String = row["contentId"]
		var slot := String(row.get("slot", ""))
		if _wearable_re.search(id) == null or slots.has(slot) or out.has(id):
			continue
		slots[slot] = true
		out.append(id)
		if out.size() >= GSGameAvatarLoadoutMessage.MAX_WEARABLES:
			break
	return out


## The uploaded model's content id from the read (`MODEL`, the backbone's `model` row), "" for the stock figure.
static func parse_model(actions: Variant) -> String:
	var row: Variant = (actions as Dictionary).get(MODEL_KEY) if actions is Dictionary else null
	if not row is Dictionary or not (row as Dictionary).get("contentId") is String:
		return ""
	if _model_re == null:
		_model_re = RegEx.create_from_string(_MODEL_RE)
	return row["contentId"] if _model_re.search(row["contentId"]) != null else ""


## The uploaded model [param peer_id] wears, as last read; "" for the stock figure.
func model_of(peer_id: int) -> String:
	return _models.get(peer_id, "")


## The wearable ids [param peer_id] has equipped, as last read.
func wearables_of(peer_id: int) -> PackedStringArray:
	return _wearing.get(peer_id, PackedStringArray())


## The backbone's `actions` as wire entries: built-ins by known id, uploads by a well-formed `action/<id>/<version>` and a clip name.
## A kind the site answered, even empty, stays as it is (the app may have it switched off); a kind the answer leaves out gets its built-ins.
## Null for anything that is not an object, or a kind over [member max_per_kind].
static func parse(actions: Variant) -> Variant:
	if not actions is Dictionary:
		return null
	if _content_re == null:
		_content_re = RegEx.create_from_string(_CONTENT_RE)
	var out: Array = []
	var seen := {}
	for kind in GSGameAvatarLoadoutMessage.KINDS.size():
		var key: String = GSGameAvatarLoadoutMessage.KINDS[kind].to_upper()
		var answered: bool = (actions as Dictionary).get(key) is Array
		var rows: Variant = (actions as Dictionary).get(key, [])
		var taken := 0
		for row: Variant in (rows if rows is Array else []):
			if max_per_kind > 0 and taken >= max_per_kind:
				GSLog.warn(CHANNEL, "loadout over max_per_kind; refused", {"kind": key, "max": max_per_kind})
				return null
			if not row is Dictionary:
				continue
			var d: Dictionary = row
			var entry := {}
			if d.get("builtin") is String:
				var b: String = d["builtin"]
				if STARTER_KINDS.get(b, -1) == kind:
					entry = {"id": b, "kind": kind, "loop": STARTER_LOOPS.has(b), "clip": ""}
			elif d.get("contentId") is String and _content_re.search(d["contentId"]) != null \
					and d.get("clip") is String and not (d["clip"] as String).is_empty() \
					and (d["clip"] as String).length() <= GSGameAvatarLoadoutMessage.MAX_CLIP:
				entry = {"id": d["contentId"], "kind": kind, "loop": d.get("loop") == true, "clip": d["clip"]}
			if entry.is_empty() or seen.has(entry["id"]):
				continue
			seen[entry["id"]] = true
			out.append(entry)
			taken += 1
		if taken == 0 and not answered:
			for b: String in STARTER_KINDS:
				if STARTER_KINDS[b] == kind and not seen.has(b):
					seen[b] = true
					out.append({"id": b, "kind": kind, "loop": STARTER_LOOPS.has(b), "clip": ""})
	return out


func _pump() -> void:
	while _in_flight < max_concurrent and not _queue.is_empty():
		var peer: int = _queue.pop_front()
		_in_flight += 1
		_read.call_deferred(peer, int(_gen.get(peer, 0)))


func _read(peer_id: int, gen: int) -> void:
	var key := _key_for(peer_id)
	var res: GSResult = GSResult.success(null)
	if key != "":
		reads += 1
		if fetch_fn.is_valid():
			res = await fetch_fn.call(key)
		else:
			res = await _fetch(key)
	_in_flight -= 1
	# Gone, or left and a new player took the peer id, while the read was out: not theirs.
	if _peers.has(peer_id) and int(_gen.get(peer_id, 0)) == gen:
		_adopt(peer_id, res)
	_pump()


func _adopt(peer_id: int, res: GSResult) -> void:
	if res == null or not res.ok:
		refused += 1
		GSLog.debug(CHANNEL, "loadout not read; starter set", {"peer": peer_id,
			"why": res.error.message if res != null and res.error != null else "no result"})
		return
	_adopt_model(peer_id, parse_model(res.value))
	var entries: Variant = parse(res.value)
	if entries == null:
		return
	var worn := parse_wearables(res.value)
	# A re-read that changed nothing is not worth a message to every player.
	if _loadouts.has(peer_id) and _loadouts[peer_id] == entries and _wearing.get(peer_id, PackedStringArray()) == worn:
		return
	_loadouts[peer_id] = entries
	_wearing[peer_id] = worn
	GSLog.debug(CHANNEL, "loadout read", {"peer": peer_id, "entries": (entries as Array).size()})
	_send(peer_id, entries, 0)


## Kept apart from the loadout: either may change, or be unreadable, without the other.
func _adopt_model(peer_id: int, id: String) -> void:
	if model_of(peer_id) == id:
		return
	if id == "":
		var _m := _models.erase(peer_id)
	else:
		_models[peer_id] = id
	_send_model(peer_id, 0)


func _send_model(actor: int, to_peer: int) -> void:
	if net == null:
		return
	var m := ModelMessage.new()
	m.actor = actor
	m.id = model_of(actor)
	var targets: Array = [to_peer] if to_peer > 0 else _peers.keys()
	for p: int in targets:
		if not net.messages.peer_has(p, ModelMessage.NAME):
			continue
		var sent := net.send(m, p)
		if not sent.ok:
			GSLog.debug(CHANNEL, "avatar model not sent", {"to": p, "why": sent.error.message})


func _send(actor: int, entries: Array, to_peer: int) -> void:
	if net == null:
		return
	var m := GSGameAvatarLoadoutMessage.new()
	m.actor = actor
	m.entries = entries
	m.wearables = _wearing.get(actor, PackedStringArray())
	var targets: Array = [to_peer] if to_peer > 0 else _peers.keys()
	for p: int in targets:
		if not net.messages.peer_has(p, GSGameAvatarLoadoutMessage.NAME):
			continue
		var sent := net.send(m, p)
		if not sent.ok:
			GSLog.debug(CHANNEL, "loadout not sent", {"to": p, "why": sent.error.message})


func _key_for(peer_id: int) -> String:
	var key := ""
	if key_fn.is_valid():
		key = String(key_fn.call(peer_id))
	elif server != null and server.has_method(&"session_of"):
		var session: Object = server.call(&"session_of", peer_id)
		var identity: Object = session.get("identity") if session != null else null
		var claims: Variant = identity.get("claims") if identity != null else null
		if claims is Dictionary and (claims as Dictionary).get("scoped_key") is String:
			key = claims["scoped_key"]
	if _key_re == null:
		_key_re = RegEx.create_from_string(_KEY_RE)
	return key if _key_re.search(key) != null else ""


## `[base, token]` from the overrides or the registry's `gs_backbone_client`, as GameSpice Platform finds it.
func _credential() -> PackedStringArray:
	if base_url != "" and token != "":
		return PackedStringArray([base_url.trim_suffix("/"), token])
	var client: Object = GSRegistry.get_service(&"gs_backbone_client")
	var cfg: Object = client.get("config") if client != null else null
	if cfg == null or not cfg.has_method("integration_endpoint"):
		return PackedStringArray()
	var t := str(cfg.get("integration_token")).strip_edges()
	if t == "":
		return PackedStringArray()
	return PackedStringArray([str(cfg.call("integration_endpoint", "")).trim_suffix("/"), t])


func _fetch(key: String) -> GSResult:
	var cred := _credential()
	if cred.is_empty():
		return GSResult.success(null)
	if _http == null:
		_http = GSHttp.new()
		_http.name = "Http"
		_http.timeout_sec = 8.0
		_http.max_retries = 1
		add_child(_http)
	var res: GSResult = await _http.get_json("%s/user/%s/avatar" % [cred[0], key.uri_encode()],
		{"Authorization": "Bearer %s" % cred[1], "Accept": "application/json"})
	if not res.ok:
		if res.error != null and res.error.http_status == 404:
			return GSResult.success(null)
		return res.wrap("reading avatar actions")
	var body: Dictionary = res.value if res.value is Dictionary else {}
	var actions: Variant = body.get("actions")
	var worn: Variant = body.get("wearables")
	var model: Variant = body.get("model")
	if (worn is Array and not (worn as Array).is_empty()) or model is Dictionary:
		# Carried beside the kinds, which [method parse] never reads; no actions still means the starters.
		var merged: Dictionary = (actions as Dictionary).duplicate() if actions is Dictionary else {}
		merged[WEARABLES_KEY] = worn
		merged[MODEL_KEY] = model
		return GSResult.success(merged)
	return GSResult.success(actions)


func describe() -> Dictionary:
	return {"players": _peers.size(), "loadouts": _loadouts.size(), "models": _models.size(), "queued": _queue.size(),
		"in_flight": _in_flight, "reads": reads, "refused": refused}

class_name GSGameWorkbenchRemoteClient
extends RefCounted

## The client half of the remote workbench: learns from the server whether this player may edit, and forwards edits.
##
## It only says what to draw. The server re-checks every request, so a client that lies about [member allowed] gets a refusal logged against its uid and nothing else.

const CHANNEL := "game.workbench"
## The actor the client's own api edits as; honoured only while [member allowed].
const ACTOR := "workbench-remote-client"

## The server says this player holds a workbench flag.
signal access_changed(allowed: bool)
## The server answered request [param seq]: [param reply] is {ok, value} or {ok: false, error: {code, message}}.
signal replied(seq: int, reply: Dictionary)
## The server refused a request; the local panel's optimistic edit is out of date.
signal refused(seq: int, message: String)

var allowed: bool = false
var flags := PackedStringArray()
## The secret of the server process this game started ([GSGameHostProof]), sent with [method ask]; "" for any other server.
var proof: String = ""
## The server accepted [member proof]: it is this player's own, so its saved files are too.
var owner: bool = false
## Requests per second sent to somebody else's server, and how many may go at once; more wait in line. Keep under the server's limiter (4 a second, 8 at once). 0 sends at once.
var pace_per_sec: float = 3.0
var pace_burst: float = 6.0

var _net: GSNetManager = null
var _seq := 0
var _queue: Array[GSGameWorkbenchMessage] = []
var _tokens := 6.0
var _tokens_ms := 0
var _pumping := false


## Registers the message and starts listening. Call before the schema seals, on the client's manager.
static func attach(net: GSNetManager) -> GSGameWorkbenchRemoteClient:
	var made := GSGameWorkbenchMessage.register(net)
	if not made.ok:
		return null
	# Every game's client comes through here before its seal, so this wires the map layer for all of them.
	var _layers := GSGameMapLayers.attach(net)
	var c := GSGameWorkbenchRemoteClient.new()
	c._net = net
	var _on := net.messages.on(GSGameWorkbenchMessage.NAME, c._on_message)
	return c


## Asks the server where this player stands; call once connected.
func ask() -> void:
	var m := GSGameWorkbenchMessage.new()
	m.kind = GSGameWorkbenchMessage.KIND_ASK
	m.text = proof
	_send(m)


## Whether the local actor [param actor] may do [param flag] on this client's api: only [constant ACTOR], only while allowed.
func permit(actor: Variant, flag: String) -> bool:
	return actor is String and actor == ACTOR and allowed and flags.has(flag)


## Sends [param req] to the server. Value: its seq.
func request(req: Dictionary) -> int:
	_seq += 1
	var m := GSGameWorkbenchMessage.new()
	m.kind = GSGameWorkbenchMessage.KIND_REQUEST
	m.seq = _seq
	m.text = JSON.stringify(req)
	_queue.append(m)
	_pump()
	return _seq


## Requests still waiting for their turn.
func waiting() -> int:
	return _queue.size()


func _pump() -> void:
	var now := Time.get_ticks_msec()
	if _tokens_ms == 0:
		_tokens = pace_burst
	else:
		_tokens = minf(pace_burst, _tokens + (now - _tokens_ms) * 0.001 * pace_per_sec)
	_tokens_ms = now
	var free := owner or pace_per_sec <= 0.0
	while not _queue.is_empty() and (free or _tokens >= 1.0):
		if not free:
			_tokens -= 1.0
		_send(_queue.pop_front())
	if _queue.is_empty() or _pumping:
		return
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	_pumping = true
	tree.create_timer(0.1, true, false, true).timeout.connect(_pump_again, CONNECT_ONE_SHOT)


func _pump_again() -> void:
	_pumping = false
	_pump()


## Applies a decoded frame; also the entry point of a suite.
func handle_message(m: GSGameWorkbenchMessage) -> void:
	match m.kind:
		GSGameWorkbenchMessage.KIND_ACCESS:
			var was := allowed
			allowed = m.allowed
			owner = allowed and m.text == GSGameWorkbenchMessage.OWNER
			if not allowed:
				_queue.clear()
			flags = PackedStringArray(m.flags.split(",", false)) if allowed else PackedStringArray()
			if was != allowed:
				access_changed.emit(allowed)
		GSGameWorkbenchMessage.KIND_REPLY:
			var json := JSON.new()
			var parsed: Variant = json.data if json.parse(m.text) == OK else null
			if not (parsed is Dictionary):
				return
			replied.emit(m.seq, parsed)
			if not bool((parsed as Dictionary).get("ok", false)):
				refused.emit(m.seq, str(((parsed as Dictionary).get("error", {}) as Dictionary).get("message", "refused")))


func _on_message(message: GSNetMessage) -> void:
	var m := message as GSGameWorkbenchMessage
	if m != null:
		handle_message(m)


func _send(m: GSGameWorkbenchMessage) -> void:
	if _net == null:
		return
	var sent := _net.send(m)
	if not sent.ok:
		GSLog.debug(CHANNEL, "workbench frame not sent", {"why": sent.error.message})

class_name GSGameMapLayerPipe
extends RefCounted

## Bodies of any size over the map layer's message: cut into pieces, sent a few a frame for each peer so a large layer never fills the transport's buffer, and put together again. Everything for one peer keeps its order.

## Bytes in a piece. A client's must stay under the server's `max_client_payload`.
var piece := 16384
## Frames a second to one peer: a client stays far under the server's `client_message_rate`, a server fills no transport buffer.
var rate := 60.0
## The largest body taken, in bytes; 0 takes any.
var max_body := 0

var _net: GSNetManager = null
var _credit := 0.0
## peer -> frames waiting.
var _out: Dictionary = {}
## "peer|kind" -> {seq, total, data}
var _in: Dictionary = {}


func _init(net: GSNetManager) -> void:
	_net = net
	if not net.is_server:
		# Leave room for the frame's own fields and the map's name.
		piece = maxi(net.config.max_client_payload - 1024, 128)


func busy() -> bool:
	return not _out.is_empty()


func push(peer: int, m: GSGameMapLayerMessage) -> void:
	if not _out.has(peer):
		_out[peer] = []
	(_out[peer] as Array).append(m)


func push_body(peer: int, kind: int, seq: int, map: String, body: PackedByteArray) -> void:
	var at := 0
	while at < body.size():
		var m := GSGameMapLayerMessage.new()
		m.kind = kind
		m.seq = seq
		m.map = map
		m.offset = at
		m.total = body.size()
		m.data = body.slice(at, at + piece)
		at += m.data.size()
		push(peer, m)


## Sends what [param delta] seconds allow.
func pump(delta: float) -> void:
	_credit = minf(_credit + delta * rate, 8.0)
	var frames := int(_credit)
	_credit -= frames
	for peer: int in _out.keys():
		var waiting: Array = _out[peer]
		for i in mini(frames, waiting.size()):
			var sent := _net.send(waiting.pop_front(), peer)
			if not sent.ok:
				GSLog.debug("game.map_layer", "frame not sent", {"peer": peer, "why": sent.error.message})
		if waiting.is_empty():
			_out.erase(peer)


## Takes a piece; the whole body once the last one is in, empty until then. A piece out of order drops the body.
func take(m: GSGameMapLayerMessage) -> PackedByteArray:
	var key := "%d|%d" % [m.sender_peer_id, m.kind]
	if max_body > 0 and m.total > max_body:
		return PackedByteArray()
	if m.offset == 0:
		_in[key] = {"seq": m.seq, "total": m.total, "data": PackedByteArray()}
	var body: Dictionary = _in.get(key, {})
	if body.is_empty():
		return PackedByteArray()
	var got: PackedByteArray = body["data"]
	if body["seq"] != m.seq or body["total"] != m.total or got.size() != m.offset:
		_in.erase(key)
		return PackedByteArray()
	got.append_array(m.data)
	if got.size() < m.total:
		body["data"] = got
		return PackedByteArray()
	_in.erase(key)
	return got


func forget(peer: int) -> void:
	_out.erase(peer)
	for kind: int in GSGameMapLayerMessage.BODIES:
		_in.erase("%d|%d" % [peer, kind])


func clear() -> void:
	_out.clear()
	_in.clear()

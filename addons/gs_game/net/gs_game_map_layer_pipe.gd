class_name GSGameMapLayerPipe
extends GSSimGameMapPipe

## Bodies of any size over the map layer's message: cut into pieces, sent a few a frame for each peer so a large layer never fills the transport's buffer, and put together again. Everything for one peer keeps its order.

## Bytes in a piece. A client's must stay under the server's `max_client_payload`.
var piece := 16384
## Frames a second to one peer: a client stays far under the server's `client_message_rate`, a server fills no transport buffer.
var rate := 60.0
## The largest body taken, in bytes; 0 takes any.
var max_body := 0

var _net: GSNetManager = null
var _factory: Script = GSGameMapLayerMessage
var _log_script: Script = GSLog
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

class_name GSGameWorkbenchMessage
extends GSNetMessage

## One frame of the remote workbench: a client's ask, request, or the server's access notice and reply.

const NAME := &"game.workbench"
const KIND_ASK := 0
const KIND_REQUEST := 1
const KIND_REPLY := 2
const KIND_ACCESS := 3
## Text of an ACCESS answer to the client that started this server ([GSGameHostProof]).
const OWNER := "owner"
## Wire cap on the JSON text; the server also enforces its own `max_bytes`.
const MAX_TEXT := 8192

var kind: int = KIND_ASK
## Echoed in the reply so a client can match it to its request.
var seq: int = 0
## ACCESS: whether the panel may be shown.
var allowed: bool = false
## ACCESS: the workbench flags the player holds, comma separated.
var flags: String = ""
## REQUEST: the JSON request; REPLY: the JSON reply (see [method GSWorkbenchApi.to_reply]).
var text: String = ""


func _type_name() -> StringName:
	return NAME


func _write(w: GSNetWriter) -> void:
	w.write_uint(kind, 8)
	w.write_varint(seq)
	w.write_bool(allowed)
	w.write_string(flags, 64)
	w.write_string(text, MAX_TEXT)


func _read(r: GSNetReader) -> void:
	kind = r.read_uint(8)
	seq = r.read_varint()
	allowed = r.read_bool()
	flags = r.read_string(64)
	text = r.read_string(MAX_TEXT)


func _validate() -> GSResult:
	if kind > KIND_ACCESS:
		return GSResult.fail(GSError.CODE_INVALID, "workbench frame kind out of range")
	return GSResult.success(true)


## Registers the type on [param net]'s manager, both ends, before the schema seals. Not required, so an old peer still connects.
static func register(net: GSNetManager) -> GSResult:
	if net.messages.type_names().has(String(NAME)):
		return GSResult.success(true)
	return net.messages.register(NAME, GSGameWorkbenchMessage, GSNetMessage.Delivery.RELIABLE,
		GSNetMessage.Direction.BOTH, false)

class_name GSGameMapLayerMessage
extends GSNetMessage

## One frame of the map layer: what the server's layer is, a piece of a document or of a batch of edits, and what became of an edit. [GSGameMapLayers] is both ends.

const NAME := &"game.map_layer"
## Client: tell me the layer, and every change from now on.
const KIND_ASK := 0
## Server: the layer of `map` is at revision `seq`, its text hashes to `hash` and is `size` bytes.
const KIND_ANNOUNCE := 1
## Client: send the whole document.
const KIND_WANT := 2
## A piece of a body (see [GSWireDoc]). Server: the document at revision `seq`; the edits that make revision `seq`. Client: edit `seq`; a whole replacement document.
const KIND_DOC := 3
const KIND_OPS := 4
const KIND_EDIT := 5
const KIND_PUT := 6
## Client: write the layer to disk.
const KIND_SAVE := 7
## Server: request `seq` was done, or refused with `text`.
const KIND_RESULT := 8
const BODIES := [KIND_DOC, KIND_OPS, KIND_EDIT, KIND_PUT]
## The largest piece the wire takes; the sender chooses its own, smaller one.
const MAX_PIECE := 1 << 16
const MAX_TEXT := 512

var kind: int = KIND_ASK
## The revision (server) or the request's number (client).
var seq: int = 0
var map: String = ""
var hash: String = ""
var size: int = 0
## Where [member data] starts in a body of [member total] bytes.
var offset: int = 0
var total: int = 0
var data := PackedByteArray()
var ok: bool = false
var text: String = ""


func _type_name() -> StringName:
	return NAME


func _validate() -> GSResult:
	if kind > KIND_RESULT:
		return GSResult.fail(GSError.CODE_INVALID, "map layer frame kind out of range")
	if BODIES.has(kind) and (data.is_empty() or offset < 0 or offset + data.size() > total):
		return GSResult.fail(GSError.CODE_INVALID, "map layer piece outside its body")
	return GSResult.success(true)


## Registers the type on [param net]'s manager, both ends, before the schema seals. Not required, so an old peer still connects.
static func register(net: GSNetManager) -> GSResult:
	if net.messages.type_names().has(String(NAME)):
		return GSResult.success(true)
	return net.messages.register(NAME, GSGameMapLayerMessage, GSNetMessage.Delivery.RELIABLE,
		GSNetMessage.Direction.BOTH, false)

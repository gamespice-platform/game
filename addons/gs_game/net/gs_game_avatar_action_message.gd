class_name GSGameAvatarActionMessage
extends GSNetMessage

## An avatar action starting: a client asks (id, loop), the server checks and tells everyone
## (who, id, loop, the server tick it began on).

const NAME := &"game.avatar_action"
const PeerMessage := preload("gs_game_avatar_peer_message.gd")
const ModelMessage := preload("gs_game_avatar_model_message.gd")

## The peer playing it; the server writes it, a client's request leaves it 0.
var actor: int = 0
var id: String = ""
var loop: bool = false
var start_tick: int = 0


func _type_name() -> StringName:
	return NAME


func _write(w: GSNetWriter) -> void:
	w.write_varint(actor)
	w.write_string(id, 32)
	w.write_bool(loop)
	w.write_uint(start_tick, 32)


func _read(r: GSNetReader) -> void:
	actor = r.read_varint()
	id = r.read_string(32)
	loop = r.read_bool()
	start_tick = r.read_uint(32)


func _validate() -> GSResult:
	if id == "" or id.length() > 32:
		return GSResult.fail(GSError.CODE_INVALID, "avatar action id out of range")
	return GSResult.success(true)


## Registers the type on [param net]'s manager: call on both ends, before the schema is sealed; a peer without it still plays.
## Also registers [GSGameAvatarLoadoutMessage], [GSGameAvatarLoadoutAsk] and the peer identity
## (gs_game_avatar_peer_message.gd) and uploaded model (gs_game_avatar_model_message.gd), so every caller hears
## other players' loadouts, finds their figures and draws the avatar they uploaded.
static func register(net: GSNetManager) -> GSResult:
	if not net.messages.type_names().has(String(GSGameAvatarLoadoutMessage.NAME)):
		var _l := net.messages.register(GSGameAvatarLoadoutMessage.NAME, GSGameAvatarLoadoutMessage,
			GSNetMessage.Delivery.RELIABLE, GSNetMessage.Direction.TO_CLIENT, false)
	if not net.messages.type_names().has(String(GSGameAvatarLoadoutAsk.NAME)):
		var _a := net.messages.register(GSGameAvatarLoadoutAsk.NAME, GSGameAvatarLoadoutAsk,
			GSNetMessage.Delivery.RELIABLE, GSNetMessage.Direction.TO_SERVER, false)
	if not net.messages.type_names().has(String(PeerMessage.NAME)):
		var _p := net.messages.register(PeerMessage.NAME, PeerMessage,
			GSNetMessage.Delivery.RELIABLE, GSNetMessage.Direction.TO_CLIENT, false)
	if not net.messages.type_names().has(String(ModelMessage.NAME)):
		var _m := net.messages.register(ModelMessage.NAME, ModelMessage,
			GSNetMessage.Delivery.RELIABLE, GSNetMessage.Direction.TO_CLIENT, false)
	var registered := net.messages.register(NAME, GSGameAvatarActionMessage, GSNetMessage.Delivery.RELIABLE,
		GSNetMessage.Direction.BOTH, false)
	if registered.ok and not net.is_server:
		_connect_client(net)
	return registered


## Every game adds its avatar actions before its netcode exists; the client published then gets [param net] here.
static func _connect_client(net: GSNetManager) -> void:
	var c: Object = GSRegistry.get_service(GSGameClientAvatars.SERVICE)
	if c == null or not is_instance_valid(c):
		return
	var actions := c.get(&"avatar_actions") as GSGameAvatarActionClient
	if actions != null and not is_instance_valid(actions.net):
		actions.connect_net(net)

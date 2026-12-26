@tool
extends RefCounted

## The backbone client [GSGameServices] hands the chat relay: a line's `gameId` goes out as the
## sender's account id, which the site applies chat restrictions by. The router's key stays the
## session number, because other clients are sent it; a guest's line keeps that too.

## A [GSGameServices], untyped on purpose: it preloads this script, and a typed reference back
## makes a cycle whose parser data GDScript never frees (22 MB of a server's memory).
var _services: Object = null
var _backbone: Object = null

## Router key to account id, noted as each line is accepted: a queued line may outlive its sender.
var _accounts: Dictionary = {}


func _init(services: Object, backbone: Object) -> void:
	_services = services
	_backbone = backbone


## Connect to the router's `message_accepted` BEFORE the relay does, which posts from it.
func note(message: Object, _recipients: PackedInt32Array) -> void:
	var key := str(message.get("sender_key"))
	_accounts.erase(key)

	if key == "" or _services.server == null:
		return

	for session: GSClientSession in _services.server.sessions():
		if _services._key_of(session.peer_id) != key:
			continue

		var uid := session.uid()

		if uid.begins_with("tmc:") or uid.begins_with("backbone:"):
			_accounts[key] = uid

		return


func post_integration(path: String, body: Dictionary) -> Variant:
	var player: Variant = body.get("player")

	if player is Dictionary and _accounts.has((player as Dictionary).get("gameId")):
		body = body.duplicate(true)
		body["player"]["gameId"] = _accounts[body["player"]["gameId"]]

	return await _backbone.call("post_integration", path, body)


func get_integration(path: String, query: Dictionary) -> Variant:
	return await _backbone.call("get_integration", path, query)

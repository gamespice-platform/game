extends GSNetMessage

## Which session a peer is (server to clients), so a client, which has no add_player map, can find
## the figure of the peer an avatar action or loadout names. A [member userid] of 0 forgets them.
## No class_name: consumers preload it, so linking this needs no re-import.

const NAME := &"game.avatar_peer"

var actor: int = 0
var userid: int = 0


func _type_name() -> StringName:
	return NAME


func _write(w: GSNetWriter) -> void:
	w.write_varint(actor)
	w.write_varint(userid)


func _read(r: GSNetReader) -> void:
	actor = r.read_varint()
	userid = r.read_varint()


func _validate() -> GSResult:
	if actor <= 0 or userid < 0:
		return GSResult.fail(GSError.CODE_INVALID, "avatar peer out of range")
	return GSResult.success(true)

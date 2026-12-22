extends GSNetMessage

## Which uploaded model a peer wears (server to clients), as the site's `avatar/<id>/<version>`; the
## client finds the file in the site's library, never on this wire. An empty [member id] takes it off.
## No class_name: consumers preload it, so linking this needs no re-import.

const NAME := &"game.avatar_model"

## Longest id: `avatar/` and two numbers of ten digits.
const MAX_ID := 32

var actor: int = 0
var id: String = ""


func _type_name() -> StringName:
	return NAME


func _write(w: GSNetWriter) -> void:
	w.write_varint(actor)
	w.write_string(id, MAX_ID)


func _read(r: GSNetReader) -> void:
	actor = r.read_varint()
	id = r.read_string(MAX_ID)


func _validate() -> GSResult:
	if actor <= 0 or id.length() > MAX_ID or (id != "" and not id.begins_with("avatar/")):
		return GSResult.fail(GSError.CODE_INVALID, "avatar model out of range")
	return GSResult.success(true)

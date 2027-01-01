extends RefCounted

## Uploaded avatar models on figures, for [GSGameAvatarActionClient]: which peer wears which, and putting it on
## a figure that can ([code]wear_model(scene) -> GSResult[/code] and [code]clear_model()[/code], GameSpice Player
## Char's GSHumanoidFigure, by duck typing). A figure without them keeps its stock body.

const CHANNEL := "game.avatar_model"

## Milliseconds before a model whose fetch failed is asked for again.
const REFETCH_MS := 60000

## peer id -> the content id the server said they wear.
var ids: Dictionary = {}

## peer id -> [figure instance id, content id] last put on, so each figure is dressed once.
var _on: Dictionary = {}
var _tried: Dictionary = {}


## The server's word on [param peer_id]; "" takes the model off at the next [method wear].
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func told(peer_id: int, id: String) -> void:
	if id == "" and not _on.has(peer_id):
		var _i := ids.erase(peer_id)
		return
	ids[peer_id] = id


func forget(peer_id: int) -> void:
	var _i := ids.erase(peer_id)
	var _o := _on.erase(peer_id)


## The scene of [param id] was freed: the next figure that needs it asks for it at once.
func refetch(id: String) -> void:
	var _t := _tried.erase(id)


## Dresses [param figure] with its peer's model from [param scenes] (content id -> Node3D, kept by the caller),
## or asks [param fetch] for it. True when nothing is left to do for this figure.
func wear(peer_id: int, figure: Object, scenes: Dictionary, fetch: Callable) -> bool:
	if not ids.has(peer_id):
		return true
	if figure == null or not is_instance_valid(figure) or not figure.has_method(&"wear_model"):
		return false
	var id: String = ids[peer_id]
	var now_on := [figure.get_instance_id(), id]
	if _on.get(peer_id) == now_on:
		return true
	if id == "":
		figure.call(&"clear_model")
		forget(peer_id)
		return true
	if not scenes.has(id):
		var now := Time.get_ticks_msec()
		if not _tried.has(id) or now - int(_tried[id]) > REFETCH_MS:
			_tried[id] = now
			fetch.call({"id": id})
		return false
	# Marked before it is known to fit: a model this figure refuses is refused every time.
	_on[peer_id] = now_on
	var res: Variant = figure.call(&"wear_model", (scenes[id] as Node3D).duplicate())
	if res is GSResult and not (res as GSResult).ok:
		GSLog.warn(CHANNEL, "uploaded avatar not drawn; stock figure", {"peer": peer_id, "id": id,
			"why": (res as GSResult).error.message})
		figure.call(&"clear_model")
	return true

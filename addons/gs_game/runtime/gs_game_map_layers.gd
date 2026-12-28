class_name GSGameMapLayers
extends Node

## The running map's edit layer: loads it over the base map, draws and collides its props, saves it, and keeps every client's copy the same as the server's. See docs/map-layer.md.
##
## An editor changes [member layer] and nothing else, on the server, on a client or solo; this node notices and does the rest. On a client the change shows at once and goes to the server, which checks the workbench's edit flag and either tells everyone or refuses, and a refusal puts the client's copy back.

const CHANNEL := "game.map_layer"
const NET_META := &"gs_map_layers"
const GROUP := &"gs_map_layers"
const Phys := preload("../core/gs_game_map_phys.gd")
const _M := preload("res://addons/gs_game/net/gs_game_map_layer_message.gd")

## Another map's layer is in place (or this map's, replaced whole).
signal loaded(map_id: String)
## The server refused this client's edit or save.
signal refused(why: String)
## The layer was written to [method path_of] (on a client, when the server says so).
signal saved(map_id: String)

## The document; the same object for this node's whole life.
var layer := GSGameMapLayer.new()
var catalogue: GSGamePropCatalogue = null:
	get:
		if catalogue == null:
			catalogue = GSGamePropCatalogue.make()
		return catalogue
var props: GSGameMapLayerProps = null
## Where the server (or a solo game) keeps one file per map.
var dir := "user://map_layers"
## Where a client keeps the layers it downloaded, by hash, and how many (0 keeps all).
var cache_dir := "user://map_layers/cache"
var cache_keep := 32
## Seconds after the last edit before the file is written; below 0 only [method save] writes.
var save_delay := 2.0
## func() -> Node: the node the props go under; unset means this one.
var world_fn: Callable = Callable()
## func(peer_id: int, op: String) -> bool, op "set" or "save"; unset asks the remote workbench ([method GSGameWorkbenchRemote.permits_peer]).
var permit_fn: Callable = Callable()

var _net: GSNetManager = null
var _pipe: GSGameMapLayerPipe = null
var _rev := 0
## Edits not told to anyone yet: "kind|id" -> op; [member _whole] when the document was replaced instead.
var _dirty: Dictionary = {}
var _whole := false
var _flushing := false
## Changes now arriving came from the wire (client) or are being read from disk.
var _applying := false
var _unsaved := false
## An unsaved edit came from someone who may save, so the file is written by itself.
var _autosave := false
## The edit now being applied came from a peer who may not save.
var _held := false
var _broken := false
var _save_timer: Timer = null
# Server.
var _viewers: Dictionary = {}
var _owed: Dictionary = {}
var _wants := GSRateLimiter.new(2.0, 8.0)
var _warns := GSRateLimiter.new(0.5, 4.0)
var _text := ""
var _text_rev := -1
# Client.
var _seq := 0
var _unacked: Dictionary = {}
var _announced: _M = null
## The revision asked for and not yet here, or -1.
var _wanted := -1
var _synced := false
## The placed props with physics, so one losing it is told too.
var _phys_ids: Dictionary = {}
var _telling_phys := false


func _init() -> void:
	name = "MapLayers"
	layer.changed.connect(_on_changed)
	layer.replaced.connect(_on_replaced)


## The node for [param net]'s end, made and registered on the first call; before the schema seals.
static func attach(net: GSNetManager) -> GSGameMapLayers:
	var there := of(net)
	if there != null:
		return there
	var made := GSGameMapLayerMessage.register(net)
	if not made.ok:
		GSLog.warn(CHANNEL, "map layers are off", {"why": made.error.message})
		return null
	var node := GSGameMapLayers.new()
	node._net = net
	node._pipe = GSGameMapLayerPipe.new(net)
	node._pipe.max_body = node.layer.max_bytes
	var _on := net.messages.on(GSGameMapLayerMessage.NAME, node._on_message)
	if not net.is_server:
		net.messages.peer_adopted.connect(node._on_server_known)
	net.set_meta(NET_META, node)
	net.add_child(node)
	return node


static func of(net: GSNetManager) -> GSGameMapLayers:
	if net == null or not net.has_meta(NET_META):
		return null
	return net.get_meta(NET_META) as GSGameMapLayers


## The node in this process whose layer is [param map_id]'s, the server's before a client's; null when none is.
static func current(map_id: String) -> GSGameMapLayers:
	var tree := Engine.get_main_loop() as SceneTree
	var found: GSGameMapLayers = null
	if tree == null or map_id.is_empty():
		return null
	for n in tree.get_nodes_in_group(GROUP):
		var one := n as GSGameMapLayers
		if one != null and one.layer.map_id == map_id and (found == null or one.is_authority()):
			found = one
	return found


## Puts [param map_id]'s layer into [param world], a converted map's world, before the game builds from it: control points, volumes, entities and the edits to the map's own items. Value: {applied, already, errors}. A map with no layer changes nothing.
static func patch_world(world: Dictionary, map_id: String, from_dir := "user://map_layers") -> GSResult:
	var open_now := current(map_id)
	var doc: GSGameMapLayer = open_now.layer if open_now != null else null
	if doc == null:
		doc = GSGameMapLayer.new(map_id)
		var path := file_in(from_dir, map_id)
		if FileAccess.file_exists(path):
			var read := _read_into(doc, path)
			if not read.ok:
				return read
	var patch := doc.world_patch()
	if (patch["ops"] as Array).is_empty():
		return GSResult.success({"applied": 0, "already": 0, "errors": []})
	var script := "res://addons/gs_spawn/edit/gs_spawn_world_patch.gd"
	if not ResourceLoader.exists(script):
		return GSResult.fail(GSError.CODE_UNSUPPORTED, "world edits need GameSpice Spawn")
	return GSResult.success((load(script) as GDScript).call(&"apply", world, patch))


static func file_in(folder: String, map_id: String) -> String:
	return folder.path_join(map_id.uri_encode() + ".json")


func path_of(map_id: String) -> String:
	return file_in(dir, map_id)


## Whether this end owns the document: the server, or a game with no session.
func is_authority() -> bool:
	return _net == null or _net.is_server


func is_dirty() -> bool:
	return _unsaved


## The authority's: loads [param map_id]'s layer, an empty one when it has none; "" closes it. The same map again does nothing.
func open(map_id: String) -> GSResult:
	if not is_authority():
		return GSResult.fail(GSError.CODE_STATE, "the server opens the layer")
	if map_id == layer.map_id:
		return GSResult.success(layer.count())
	if _autosave and save_delay >= 0.0:
		var _kept := save()
	var res := GSResult.success(0)
	_applying = true
	layer.map_id = map_id
	layer.clear()
	_broken = false
	if not map_id.is_empty() and FileAccess.file_exists(path_of(map_id)):
		res = _read_into(layer, path_of(map_id))
		if not res.ok:
			_broken = true
			GSLog.warn(CHANNEL, "map layer not loaded", {"map": map_id, "why": res.error.message})
	_applying = false
	_unsaved = false
	_autosave = false
	_whole = true
	_show()
	_flush()
	loaded.emit(map_id)
	if layer.count() > 0:
		GSLog.info(CHANNEL, "map layer loaded", {"map": map_id, "items": layer.count(), "props": layer.count(GSGameMapLayer.PROPS)})
	return res


## Writes the layer now. On a client this asks the server; [signal saved] or [signal refused] answers.
func save() -> GSResult:
	if layer.map_id.is_empty():
		return GSResult.fail(GSError.CODE_STATE, "no map is open")
	if not is_authority():
		_flush()
		var m := _M.new()
		m.kind = _M.KIND_SAVE
		_seq += 1
		m.seq = _seq
		_send(0, m)
		return GSResult.success(false)
	var path := path_of(layer.map_id)
	if _broken:
		# The file would not load: keep it for whoever wants to mend it.
		var _moved := DirAccess.rename_absolute(path, path + ".bad")
		_broken = false
	var wrote := GSPaths.write_text(path, layer.to_text())
	if not wrote.ok:
		GSLog.warn(CHANNEL, "map layer not saved", {"map": layer.map_id, "why": wrote.error.message})
		return wrote
	_unsaved = false
	_autosave = false
	saved.emit(layer.map_id)
	return GSResult.success(true)


## The whole layer as one file, for another server or a repository.
func export_file(path: String) -> GSResult:
	return GSPaths.write_text(path, layer.to_text())


## Replaces the open map's layer with the file at [param path]; a file made on another map loads too, and is then this map's.
func import_file(path: String) -> GSResult:
	if layer.map_id.is_empty():
		return GSResult.fail(GSError.CODE_STATE, "no map is open")
	return _read_into(layer, path)


static func _read_into(doc: GSGameMapLayer, path: String) -> GSResult:
	var read := GSPaths.read_text(path)
	return doc.load_text(str(read.value)) if read.ok else read


func _enter_tree() -> void:
	add_to_group(GROUP)


func _ready() -> void:
	set_process(_pipe != null and _pipe.busy())
	_show()


func _exit_tree() -> void:
	if _autosave and save_delay >= 0.0 and is_authority():
		var _s := save()
	if is_instance_valid(props):
		props.queue_free()
	props = null


## Only runs while something waits to be sent.
func _process(delta: float) -> void:
	if not _owed.is_empty():
		# The document must not hold an edit its revision does not count.
		_flush()
	for peer: int in _owed.keys():
		if _wants.allow(peer):
			_owed.erase(peer)
			_pipe.push_body(peer, _M.KIND_DOC, _rev, layer.map_id, GSWireDoc.encode(layer.to_dict(), true))
	_pipe.pump(delta)
	set_process(_pipe.busy() or not _owed.is_empty())


## Makes the props node once there is a prop to show. Drawn by a client or a solo game; solid on both ends, except on a client whose server is in the same world.
func _show() -> void:
	if not is_inside_tree() or is_instance_valid(props) or layer.count(GSGameMapLayer.PROPS) == 0:
		return
	var under: Node = world_fn.call() if world_fn.is_valid() else self
	if under == null:
		return
	props = GSGameMapLayerProps.new()
	props.name = "MapLayerProps"
	props.visuals = DisplayServer.get_name() != "headless" and (_net == null or not _net.is_server)
	under.add_child(props)
	if not is_authority():
		var host := current(layer.map_id)
		props.collisions = host == null or not host.is_authority() or not is_instance_valid(host.props) or host.props.get_world_3d() != props.get_world_3d()
	props.bind(layer, catalogue)


func _on_changed(kind: String, id: String, item: Dictionary) -> void:
	_show()
	_note_phys(kind, id, item)
	if _applying:
		return
	_dirty["%s|%s" % [kind, id]] = {"kind": kind, "id": id, "item": item}
	_touched()


func _on_replaced() -> void:
	_show()
	_tell_phys()
	_whole = true
	_dirty.clear()
	if not _applying:
		_touched()


func _note_phys(kind: String, id: String, item: Dictionary) -> void:
	if kind == GSGameMapLayer.PROPS:
		var was := _phys_ids.erase(id)
		if item.has("phys"):
			_phys_ids[id] = true
		elif not was:
			return
	elif kind != GSGameMapLayer.MAP_PROPS:
		return
	_tell_phys()


## Tells the games, once per frame however many props changed: [code]map_phys_changed(map_id, authoritative)[/code]
## on the group [constant Phys.HOOK_GROUP].
func _tell_phys() -> void:
	if _telling_phys:
		return
	_telling_phys = true
	_say_phys.call_deferred()


func _say_phys() -> void:
	_telling_phys = false
	if is_inside_tree():
		get_tree().call_group(Phys.HOOK_GROUP, &"map_phys_changed", layer.map_id, is_authority())


## The physics props a game spawns: [param base] (the map document's [code]phys_props[/code]) with the map
## editor's changes on it. [param solids] is the document's static boxes [code][x,y,z,sx,sy,sz,yaw][/code], which
## a new row's [code]drop[/code] counts. Without a layer node the server reads the saved file.
static func phys_rows(base: Array, map_id: String, solids: Array, authoritative: bool, from_dir := "user://map_layers") -> Array:
	var node := _phys_node(map_id, authoritative)
	if node != null:
		return Phys.rows(base, node.layer, node.box_of, solids)
	var path := file_in(from_dir, map_id)
	if not authoritative or map_id.is_empty() or not FileAccess.file_exists(path):
		return base
	var doc := GSGameMapLayer.new(map_id)
	if not _read_into(doc, path).ok:
		return base
	var spare := GSGameMapLayerProps.new()
	spare.catalogue = GSGamePropCatalogue.make()
	var out := Phys.rows(base, doc, spare.box_of, solids)
	spare.free()
	return out


## Hands the placed props among [param rows] to the bodies of [param field], built from the same rows.
static func carry_phys(field: Node, rows: Array, map_id: String, authoritative: bool) -> void:
	var node := _phys_node(map_id, authoritative)
	if node != null and is_instance_valid(node.props):
		node.props.carry(field, rows)


static func _phys_node(map_id: String, authoritative: bool) -> GSGameMapLayers:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or map_id.is_empty():
		return null
	for n in tree.get_nodes_in_group(GROUP):
		var one := n as GSGameMapLayers
		if one != null and one.layer.map_id == map_id and one.is_authority() == authoritative:
			return one
	return current(map_id)


## The box round a prop's model, unscaled.
func box_of(prop: String) -> AABB:
	if is_instance_valid(props):
		return props.box_of(prop)
	var spare := GSGameMapLayerProps.new()
	spare.catalogue = catalogue
	var box := spare.box_of(prop)
	spare.free()
	return box


func _touched() -> void:
	if is_authority():
		_save_soon()
	if not _flushing:
		_flushing = true
		_flush.call_deferred()


func _save_soon() -> void:
	_unsaved = true
	if _held:
		return
	_autosave = true
	if save_delay < 0.0 or not is_inside_tree():
		return
	if _save_timer == null:
		_save_timer = Timer.new()
		_save_timer.one_shot = true
		_save_timer.timeout.connect(func() -> void:
			if _autosave:
				var _s := save())
		add_child(_save_timer)
	_save_timer.start(maxf(save_delay, 0.01))


## Tells the other end what changed since the last time.
func _flush() -> void:
	_flushing = false
	if not _whole and _dirty.is_empty():
		return
	var whole := _whole
	var ops := _dirty.values()
	var keys := _dirty.keys()
	_whole = false
	_dirty = {}
	if _net == null:
		return
	if _net.is_server:
		_rev += 1
		_drop_gone()
		if whole:
			for peer: int in _viewers:
				_announce(peer)
		elif not _viewers.is_empty():
			var body := GSWireDoc.encode({"ops": ops})
			for peer: int in _viewers:
				_pipe.push_body(peer, _M.KIND_OPS, _rev, layer.map_id, body)
			set_process(true)
	elif _synced:
		_seq += 1
		if whole:
			_unacked = {"*": _seq}
			_pipe.push_body(0, _M.KIND_PUT, _seq, layer.map_id, GSWireDoc.encode(layer.to_dict(), true))
		else:
			for key: String in keys:
				_unacked[key] = _seq
			_pipe.push_body(0, _M.KIND_EDIT, _seq, layer.map_id, GSWireDoc.encode({"ops": ops}))
		set_process(true)


func _send(peer: int, m: GSGameMapLayerMessage) -> void:
	_pipe.push(peer, m)
	set_process(true)


func _on_message(message: GSNetMessage) -> void:
	var m := message as GSGameMapLayerMessage
	if m == null:
		return
	if _net.is_server:
		_serve(m)
	else:
		_follow(m)


func _serve(m: GSGameMapLayerMessage) -> void:
	var peer := m.sender_peer_id
	match m.kind:
		_M.KIND_ASK:
			# A new connection may carry an old one's peer id: nothing of that one is owed to it, and the flush must not announce as well.
			_forget(peer)
			_flush()
			_viewers[peer] = true
			_announce(peer)
		_M.KIND_WANT:
			if _viewers.has(peer):
				_flush()
				_owed[peer] = true
				set_process(true)
		_M.KIND_EDIT, _M.KIND_PUT:
			if not _may(peer, "set"):
				# Told once, with the first piece.
				if m.offset == 0:
					_answer(peer, m.seq, GSResult.fail(GSError.CODE_FORBIDDEN, "you may not edit this map"))
				return
			var body := _pipe.take(m)
			if not body.is_empty():
				_answer(peer, m.seq, _edit_from(peer, m, body))
		_M.KIND_SAVE:
			if not _may(peer, "save"):
				_answer(peer, m.seq, GSResult.fail(GSError.CODE_FORBIDDEN, "you may not save this map"))
				return
			var wrote := save()
			_answer(peer, m.seq, wrote, "saved")


func _edit_from(peer: int, m: GSGameMapLayerMessage, body: PackedByteArray) -> GSResult:
	if m.map != layer.map_id or layer.map_id.is_empty():
		return GSResult.fail(GSError.CODE_STATE, "the server is on another map")
	var text := GSWireDoc.decode_text(body, "map edit", layer.max_bytes)
	if not text.ok:
		return text
	var json := JSON.new()
	if json.parse(str(text.value)) != OK or not (json.data is Dictionary):
		return GSResult.fail(GSError.CODE_PARSE, "the edit is not a JSON object")
	var doc: Dictionary = json.data
	var ops: Variant = doc.get("ops")
	# Without the save flag the edit is live for everyone and kept once somebody who may save does.
	_held = not _may(peer, "save", false)
	var res: GSResult
	if m.kind == _M.KIND_PUT:
		res = layer.load_dict(doc)
	elif ops is Array:
		res = layer.apply_ops(ops)
	else:
		res = GSResult.fail(GSError.CODE_PARSE, "the edit has no ops")
	_held = false
	_flush()
	GSLog.info(CHANNEL, "map layer edit", {"peer": peer, "map": layer.map_id, "ops": (ops as Array).size() if ops is Array else -1, "ok": res.ok, "error": "" if res.ok else res.error.message})
	return res


func _may(peer: int, op: String, tell := true) -> bool:
	var yes := false
	if permit_fn.is_valid():
		yes = bool(permit_fn.call(peer, op))
	else:
		var bench := GSGameWorkbenchRemote.of(_net)
		yes = bench != null and bench.permits_peer(peer, op)
	if not yes and tell and _warns.allow(peer):
		GSLog.warn(CHANNEL, "map layer request refused", {"peer": peer, "op": op})
	return yes


func _answer(peer: int, seq: int, res: GSResult, done := "") -> void:
	var m := _M.new()
	m.kind = _M.KIND_RESULT
	m.seq = seq
	m.ok = res.ok
	m.text = done if res.ok else res.error.message.left(200)
	_send(peer, m)


func _announce(peer: int) -> void:
	if _text_rev != _rev:
		_text = JSON.stringify(layer.to_dict(), "", true) if not layer.is_empty() else ""
		_text_rev = _rev
	var m := _M.new()
	m.kind = _M.KIND_ANNOUNCE
	m.seq = _rev
	m.map = layer.map_id
	m.size = _text.to_utf8_buffer().size()
	m.hash = GSHash.sha256_text(_text) if not _text.is_empty() else ""
	_send(peer, m)


func _drop_gone() -> void:
	var here := _net.peers()
	for peer: int in _viewers.keys():
		if not here.has(peer):
			_forget(peer)


func _forget(peer: int) -> void:
	_viewers.erase(peer)
	_owed.erase(peer)
	_pipe.forget(peer)


func _on_server_known(_peer: int) -> void:
	if not _net.messages.peer_has(_peer, GSGameMapLayerMessage.NAME):
		return
	_pipe.clear()
	_synced = false
	_wanted = -1
	var m := _M.new()
	m.kind = _M.KIND_ASK
	_send(0, m)


func _follow(m: GSGameMapLayerMessage) -> void:
	match m.kind:
		_M.KIND_ANNOUNCE:
			_announced = m
			_unacked.clear()
			_take_announced()
		_M.KIND_DOC:
			var body := _pipe.take(m)
			if not body.is_empty():
				_wanted = -1
			if not body.is_empty() and _announced != null and m.map == _announced.map:
				var text := GSWireDoc.decode_text(body, "map layer", layer.max_bytes)
				if text.ok:
					# An edit since the announcement makes another text; only the announced one is worth keeping.
					if m.seq == _announced.seq:
						if GSHash.sha256_text(str(text.value)) != _announced.hash:
							GSLog.warn(CHANNEL, "map layer is not the one announced", {"map": m.map})
							return
						_cache_put(_announced.hash, str(text.value))
					_replace(m.map, str(text.value), m.seq)
		_M.KIND_OPS:
			var body := _pipe.take(m)
			if not body.is_empty() and _synced:
				_follow_ops(m, body)
		_M.KIND_RESULT:
			for key: String in _unacked.keys():
				if int(_unacked[key]) <= m.seq:
					_unacked.erase(key)
			if m.ok:
				if m.text == "saved":
					saved.emit(layer.map_id)
			else:
				refused.emit(m.text)
				_want()


func _take_announced() -> void:
	var a := _announced
	if a.hash.is_empty():
		_replace(a.map, "", a.seq)
		return
	if a.map == layer.map_id and GSHash.sha256_text(JSON.stringify(layer.to_dict(), "", true)) == a.hash:
		_rev = a.seq
		_synced = true
		return
	var kept := cache_dir.path_join(a.hash + ".json")
	if a.hash.is_valid_hex_number() and FileAccess.file_exists(kept):
		var text := FileAccess.get_file_as_string(kept)
		if GSHash.sha256_text(text) == a.hash:
			_replace(a.map, text, a.seq)
			return
	# A join can announce twice (the flush, then the answer to the ask); the document already asked for is on its way.
	if _wanted == a.seq:
		return
	_want()
	_wanted = a.seq


func _want() -> void:
	_synced = false
	_dirty.clear()
	_whole = false
	var m := _M.new()
	m.kind = _M.KIND_WANT
	_send(0, m)


func _replace(map_id: String, text: String, rev: int) -> void:
	_applying = true
	layer.map_id = map_id
	var res := GSResult.success(0)
	if text.is_empty():
		layer.clear()
	else:
		res = layer.load_text(text)
	_applying = false
	_dirty.clear()
	_whole = false
	_rev = rev
	_synced = res.ok
	if not res.ok:
		GSLog.warn(CHANNEL, "the server's map layer would not load", {"map": map_id, "why": res.error.message})
	loaded.emit(map_id)


## The server's edits, except to an item this client changed since: the server has that change on its way and answers it in order.
func _follow_ops(m: GSGameMapLayerMessage, body: PackedByteArray) -> void:
	var text := GSWireDoc.decode_text(body, "map edit", layer.max_bytes)
	var json := JSON.new()
	if m.seq != _rev + 1 or not text.ok or json.parse(str(text.value)) != OK or not (json.data is Dictionary):
		_want()
		return
	_rev = m.seq
	if _unacked.has("*"):
		return
	var ops: Array = []
	for op: Dictionary in (json.data as Dictionary).get("ops", []):
		var key := "%s|%s" % [op.get("kind", ""), op.get("id", "")]
		if not _unacked.has(key) and not _dirty.has(key):
			ops.append(op)
	_applying = true
	var done := layer.apply_ops(ops)
	_applying = false
	if not done.ok:
		_want()


func _cache_put(hash_hex: String, text: String) -> void:
	var wrote := GSPaths.write_text(cache_dir.path_join(hash_hex + ".json"), text)
	if not wrote.ok:
		GSLog.debug(CHANNEL, "map layer not cached", {"why": wrote.error.message})
		return
	if cache_keep <= 0:
		return
	var files := Array(DirAccess.get_files_at(cache_dir))
	if files.size() <= cache_keep:
		return
	# File times are whole seconds, so a tie could drop the one just written.
	files.erase(hash_hex + ".json")
	files.sort_custom(func(a: String, b: String) -> bool:
		return FileAccess.get_modified_time(cache_dir.path_join(a)) > FileAccess.get_modified_time(cache_dir.path_join(b)))
	for old: String in files.slice(cache_keep - 1):
		var _gone := DirAccess.remove_absolute(cache_dir.path_join(old))

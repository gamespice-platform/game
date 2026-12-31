extends Node

## The map layer over the wire: a client gets the server's document on joining and every edit after, its own edits go up under the workbench's flags, a refused one is put back, a kept copy is not sent twice, and the file survives a reload.

const CHECKS := 37
const MAP := "test/sync map"
const PEER := 5

var _passed := 0
var _failed := 0
var _failures := PackedStringArray()
var _root := "user://test_map_layer_sync"
var _wire: Array = []
var _sent := {}
var _may := {"set": true, "save": true}
var sn: GSNetManager
var cn: GSNetManager
var server: GSGameMapLayers
var client: GSGameMapLayers
var spawn := ""
var why := [""]


func _ready() -> void:
	GSLog.print_to_stdout = false
	GSLog.mirror_to_engine = false
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		_failures.append(what)


func _net(authority: bool) -> GSNetManager:
	var n := GSNetManager.new()
	n.is_server = authority
	n.local_peer_id = 0 if authority else PEER
	n.config_file = ""
	var _s := n.setup()
	add_child(n)
	# In order and a frame late, like a socket.
	n.send_fn = func(_peer: int, payload: PackedByteArray, _d: int) -> void:
		_wire.append([authority, payload])
	return n


func _layers(n: GSNetManager, who: String) -> GSGameMapLayers:
	var l := GSGameMapLayers.attach(n)
	l.dir = _root.path_join(who)
	l.cache_dir = _root.path_join(who + "_cache")
	l.save_delay = 0.05
	n.messages.seal()
	return l


## Runs frames until [param done] holds, at most [param frames].
func _until(done: Callable, frames := 600) -> bool:
	for i in frames:
		var now := _wire
		_wire = []
		for f: Array in now:
			var from_server: bool = f[0]
			var kind := "down" if from_server else "up"
			_sent[kind] = int(_sent.get(kind, 0)) + (f[1] as PackedByteArray).size()
			_sent[kind + "_most"] = maxi(int(_sent.get(kind + "_most", 0)), (f[1] as PackedByteArray).size())
			var _r: GSResult = (cn if from_server else sn).receive(f[1], 1 if from_server else PEER)
		await get_tree().process_frame
		if _wire.is_empty() and done.call():
			return true
	return false


func _join() -> void:
	sn.add_peer(PEER)
	var _a: GSResult = cn.receive(sn.messages.schema_payload(), 1)


func _same(a: GSGameMapLayers, b: GSGameMapLayers) -> bool:
	return a.layer.to_text() == b.layer.to_text()


func _run() -> void:
	print("gs-game: map layer sync")
	_wipe(_root)
	sn = _net(true)
	server = _layers(sn, "server")
	server.permit_fn = func(_p: int, op: String) -> bool: return _may[op]
	_check(GSGameMapLayers.of(sn) == server and GSGameMapLayers.attach(sn) == server, "one node for a manager")
	_check(server.open(MAP).ok and server.layer.map_id == MAP, "a map with no layer opens empty")
	for i in 400:
		var _p := server.layer.add_prop("no_such_%d" % i, Vector3(i, 0, 0))
	spawn = str(server.layer.add(GSGameMapLayer.SPAWNS, {"pos": [1, 2, 3], "yaw": 90.0, "team": "ct"}).value)

	# Joining.
	cn = _net(false)
	client = _layers(cn, "client")
	_join()
	_check(await _until(func() -> bool: return client.layer.count() == 401), "a joining client gets the whole layer")
	_check(_same(server, client), "and it is the server's, to the byte")
	_check(client.layer.map_id == MAP, "with its map")
	_check(DirAccess.get_files_at(client.cache_dir).size() == 1, "and keeps a copy")
	_check(client.props != null and client.props.get_parent() == client, "the client makes a props node")

	# Server edits.
	var _m := server.layer.move(GSGameMapLayer.SPAWNS, spawn, Vector3(9, 9, 9))
	_sent.clear()
	_check(await _until(func() -> bool: return client.layer.position_of(GSGameMapLayer.SPAWNS, spawn) == Vector3(9, 9, 9)), "an edit on the server reaches the client")
	_check(int(_sent.get("down", 0)) < 600, "as a small frame, not the document (%d bytes)" % int(_sent.get("down", 0)))
	var _rm := server.layer.remove(GSGameMapLayer.SPAWNS, spawn)
	_check(await _until(func() -> bool: return not client.layer.has_item(GSGameMapLayer.SPAWNS, spawn)), "so does a removal")
	var _un := server.layer.undo()
	_check(await _until(func() -> bool: return client.layer.has_item(GSGameMapLayer.SPAWNS, spawn)), "and an undo")
	await _client_edits()
	await _refused_and_saved()
	await _rejoins()
	await _maps_and_files()
	_finish()


func _client_edits() -> void:
	var mine := str(client.layer.add_prop("mine", Vector3(3, 0, 3)).value)
	_check(client.layer.has_item(GSGameMapLayer.PROPS, mine), "a client's edit shows at once")
	_check(await _until(func() -> bool: return server.layer.has_item(GSGameMapLayer.PROPS, mine)), "and reaches the server")
	for i in 5:
		var _mv := client.layer.move(GSGameMapLayer.PROPS, mine, Vector3(i, 5, 0))
		var _w := await _until(func() -> bool: return true, 1)
	_check(client.layer.position_of(GSGameMapLayer.PROPS, mine) == Vector3(4, 5, 0), "an echo of an older move does not pull a dragged item back")
	_check(await _until(func() -> bool: return _same(server, client)), "and both ends agree when it settles")
	_check(server.layer.position_of(GSGameMapLayer.PROPS, mine) == Vector3(4, 5, 0), "on the last place")
	var _u2 := client.layer.undo()
	_check(await _until(func() -> bool: return server.layer.position_of(GSGameMapLayer.PROPS, mine) == client.layer.position_of(GSGameMapLayer.PROPS, mine) and _same(server, client)), "a client's undo goes up too")

	# Saved by itself.
	_check(await _until(func() -> bool: return FileAccess.file_exists(server.path_of(MAP)) and not server.is_dirty()), "the server writes the file by itself")


func _refused_and_saved() -> void:
	_may = {"set": false, "save": false}
	why = [""]
	client.refused.connect(func(w: String) -> void: why[0] = w)
	var before := server.layer.to_text()
	var bad := str(client.layer.add_prop("bad", Vector3.ZERO).value)
	_check(await _until(func() -> bool: return why[0] != "" and _same(server, client)), "a refused edit is taken back")
	_check(not client.layer.has_item(GSGameMapLayer.PROPS, bad) and server.layer.to_text() == before, "and never touched the server")

	# May edit, may not save.
	_may = {"set": true, "save": false}
	var _k := client.layer.add_prop("live", Vector3(0, 7, 0))
	_check(await _until(func() -> bool: return server.layer.count() == client.layer.count() and _same(server, client)), "the edit flag alone edits")
	for i in 30:
		await get_tree().process_frame
	_check(server.is_dirty(), "but the file waits for somebody who may save")
	why[0] = ""
	var _s1 := client.save()
	_check(await _until(func() -> bool: return why[0] != "") and server.is_dirty(), "a save without the flag is refused")
	_may["save"] = true
	var told := [""]
	client.saved.connect(func(m: String) -> void: told[0] = m)
	var _s2 := client.save()
	_check(await _until(func() -> bool: return told[0] == MAP) and not server.is_dirty(), "with it the server saves and says so")

	# Import and export through one file, from the client.
	var file := _root.path_join("one.json")
	_check(client.export_file(file).ok, "a client exports one file")
	client.layer.clear()
	_check(await _until(func() -> bool: return server.layer.is_empty()), "a client clears the layer")
	_check(client.import_file(file).ok and await _until(func() -> bool: return server.layer.count() > 400 and _same(server, client)), "and imports it back, whole")
	_check(int(_sent.get("up_most", 0)) <= sn.config.max_client_payload, "in pieces the server takes")


func _rejoins() -> void:
	sn.remove_peer(PEER)
	cn.free()
	_wire.clear()
	cn = _net(false)
	client = _layers(cn, "client")
	var _x := server.save()
	_join()
	_sent.clear()
	_check(await _until(func() -> bool: return client.layer.count() == server.layer.count()) and _same(server, client), "a rejoining client has the layer")
	print("  (rejoin: %d bytes down)" % int(_sent.get("down", 0)))

	# Kept across a join with nothing changed.
	sn.remove_peer(PEER)
	cn.free()
	_wire.clear()
	cn = _net(false)
	client = _layers(cn, "client")
	# What a dropped connection can leave under the same peer id: a document still owed, a change not yet told.
	server._owed[PEER] = true
	server._whole = true
	_join()
	_sent.clear()
	_check(await _until(func() -> bool: return client.layer.count() == server.layer.count()) and int(_sent.get("down", 0)) < 150, "and gets one announcement and no document when its copy is current (%d bytes)" % int(_sent.get("down", 0)))


func _maps_and_files() -> void:
	var n := server.layer.count()
	_check(server.open("other").ok and await _until(func() -> bool: return client.layer.map_id == "other" and client.layer.is_empty()), "a map change clears the client's layer")
	_check(server.open(MAP).ok and server.layer.count() == n, "the first map's layer loads from its file")
	_check(await _until(func() -> bool: return client.layer.count() == n), "on the client too")
	_check(GSGameMapLayers.current(MAP) == server, "the server's node answers for the map")

	# The world hook.
	var none := GSGameMapLayers.patch_world({}, "nothing here", _root)
	_check(none.ok and int((none.value as Dictionary)["applied"]) == 0, "a map with no layer patches nothing")

	# A file that will not load is kept.
	var _o := server.open("")
	var _w2 := GSPaths.write_text(server.path_of("broken"), "{not json")
	_check(not server.open("broken").ok and server.layer.is_empty(), "a broken file opens empty and says so")
	var _a2 := server.layer.add_prop("x", Vector3.ZERO)
	_check(server.save().ok and FileAccess.file_exists(server.path_of("broken") + ".bad"), "and is set aside, not overwritten")


func _finish() -> void:
	cn.free()
	sn.free()
	_wipe(_root)
	for f in _failures:
		print("  FAIL ", f)
	if _passed + _failed != CHECKS:
		print("  FAIL expected %d checks, ran %d" % [CHECKS, _passed + _failed])
		_failed += 1
	print("map layer sync: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _wipe(folder: String) -> void:
	if not DirAccess.dir_exists_absolute(folder):
		return
	for d in DirAccess.get_directories_at(folder):
		_wipe(folder.path_join(d))
	for f in DirAccess.get_files_at(folder):
		var _r := DirAccess.remove_absolute(folder.path_join(f))
	var _d := DirAccess.remove_absolute(folder)

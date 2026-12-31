extends Node

## The map editor's Props tab over the edit layer: solo, on a listen server, and on a client whose edits the server checks.

const CHECKS := 27
const MAP := "test/props map"
const PEER := 5
const Props := preload("res://addons/gs_game/runtime/gs_game_map_edit_props.gd")
const Model := preload("res://addons/gs_game/runtime/gs_game_map_edit_model.gd")
const Shell := preload("res://addons/gs_game/runtime/gs_game_map_edit_shell.gd")

var _passed := 0
var _failures := PackedStringArray()
var _root := "user://test_map_edit_props"
var _wire: Array = []
var _may := {"set": true, "save": true}
var _said: Array[String] = []
var sn: GSNetManager
var cn: GSNetManager


func _ready() -> void:
	GSLog.print_to_stdout = false
	GSLog.mirror_to_engine = false
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failures.append(what)


func _run() -> void:
	print("gs-game: map editor props tab")
	_wipe(_root)
	await _solo()
	await _window()
	_mode()
	await _remote()
	_wipe(_root)
	for f in _failures:
		print("  FAIL ", f)
	var ran := _passed + _failures.size()
	if ran != CHECKS:
		print("  FAIL expected %d checks, ran %d" % [CHECKS, ran])
	print("map edit props: %d passed, %d failed" % [_passed, _failures.size() + int(ran != CHECKS)])
	get_tree().quit(1 if ran != CHECKS or not _failures.is_empty() else 0)


func _local(dir: String) -> GSGameMapLayers:
	var l := GSGameMapLayers.new()
	l.dir = _root.path_join(dir)
	l.save_delay = -1.0
	add_child(l)
	var _o := l.open(MAP)
	return l


func _model(provider: Props) -> Model:
	var m := Model.new()
	m.status.connect(func(text: String) -> void: _said.append(text))
	m.add(provider, {"map_id": MAP})
	var _t := m.open_tab("props")
	return m


func _solo() -> void:
	var allowed := [false]
	var p := Props.new(func() -> bool: return allowed[0], func() -> String: return MAP)
	_check(not p.refuse_reason().is_empty(), "no permission, no tab")
	allowed[0] = true
	_check(not p.refuse_reason().is_empty(), "no edit layer, no tab")
	var layers := _local("solo")
	_check(p.refuse_reason().is_empty(), "a solo game with a layer has the tab")
	var m := _model(p)
	var kinds := p.kinds()
	_check(kinds.size() >= 40 and kinds[0].get("icon") is Texture2D, "the palette offers the installed props with pictures (%d)" % kinds.size())
	m.set_brush("crate")
	var id := m.create(Vector3(2, 0, 3), Vector3(1, 0, 0))
	_check(layers.layer.has_item("props", id) and m.primary() == id and m.total() == 1, "the palette places a prop and selects it")
	_check(is_equal_approx(float(p.placement(id)["yaw"]), -90.0), "facing the way asked")
	var base: Vector3 = p.placement(id)["size"]
	_check(base.x > 0.0 and p.outline(id).size.is_equal_approx(base), "its size is its mesh box")
	_check(p.place(id, {"pos": Vector3(4, 0, 3), "yaw": 45.0}) and GSGameMapLayer.vec(layers.layer.item("props", id)["rot"]).y == 45.0, "move and turn are stored")
	_check(p.place(id, {"size": base * 2.0}) and GSGameMapLayer.vec(layers.layer.item("props", id)["scale"]).is_equal_approx(Vector3.ONE * 2.0), "resizing scales the prop")
	_check(p.set_property(id, "scale", 3.0) and (p.placement(id)["size"] as Vector3).is_equal_approx(base * 3.0), "one scale number scales all three")
	_check(p.set_property(id, "pitch", 30.0) and p.set_property(id, "collide", false) and layers.layer.item("props", id)["collide"] == false, "pitch and solid are properties")
	_check(not p.set_property(id, "prop", "no-such-prop") and p.properties(id).size() == 6, "a prop that is not installed is refused")
	var _d := m.duplicate_selected()
	_check(m.total() == 2 and layers.layer.count("props") == 2, "duplicate")
	var _r := m.remove_selected()
	_check(layers.layer.count("props") == 1, "delete")
	_check(m.undo() and layers.layer.count("props") == 2 and m.redo() and layers.layer.count("props") == 1, "undo and redo")
	var text := p.export_text()
	_check(p.save().is_empty() and FileAccess.file_exists(layers.path_of(MAP)), "save writes the layer")
	_check(p.revert().is_empty() and layers.layer.count() == 0, "revert takes back what this session placed")
	_check(p.import_text(text).is_empty() and layers.layer.count("props") == 1 and not p.import_text("junk").is_empty(), "export and import")
	m.drop(p)
	await get_tree().process_frame
	layers.free()


func _window() -> void:
	var layers := _local("window")
	var camera := Camera3D.new()
	add_child(camera)
	var shell := Shell.new()
	shell.camera = camera
	shell.map_id = MAP
	add_child(shell)
	var p := Props.new()
	shell.model.add(p, {"map_id": MAP})
	var _t := shell.model.open_tab("props")
	await get_tree().process_frame
	var list: Control = shell.list_dock
	var search: LineEdit = list.palette_search
	var buttons: Array[Node] = list.palette.get_children()
	_check(search.visible and buttons.size() == p.kinds().size(), "a long palette has its own search")
	search.text_changed.emit("CRATE")
	var shown := 0
	for b in buttons:
		shown += int((b as Button).visible)
	_check(shown >= 2 and shown < buttons.size(), "it filters the palette (%d)" % shown)
	shell.free()
	camera.free()
	layers.free()


func _mode() -> void:
	var mode := GSGameMapEditMode.new()
	add_child(mode)
	_check(mode.find_provider("props") != null, "the map editor mode has the Props tab by itself")
	var layers := _local("mode")
	mode.map_id_fn = func() -> String: return MAP
	_check(not mode.refuse_reason().is_empty(), "which stays shut without the workbench permission")
	layers.free()
	mode.free()


func _net(authority: bool) -> GSNetManager:
	var n := GSNetManager.new()
	n.is_server = authority
	n.local_peer_id = 0 if authority else PEER
	n.config_file = ""
	var _s := n.setup()
	add_child(n)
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


func _until(done: Callable, frames := 600) -> bool:
	for i in frames:
		var now := _wire
		_wire = []
		for f: Array in now:
			var from_server: bool = f[0]
			var _r: GSResult = (cn if from_server else sn).receive(f[1], 1 if from_server else PEER)
		await get_tree().process_frame
		if _wire.is_empty() and done.call():
			return true
	return false


func _remote() -> void:
	sn = _net(true)
	var server := _layers(sn, "server")
	server.permit_fn = func(_p: int, op: String) -> bool: return _may[op]
	var _o := server.open(MAP)
	cn = _net(false)
	var client := _layers(cn, "client")
	sn.add_peer(PEER)
	var _a: GSResult = cn.receive(sn.messages.schema_payload(), 1)
	var _j := await _until(func() -> bool: return client.layer.map_id == MAP)
	_check(GSGameMapLayers.current(MAP) == server, "a listen host edits the server's layer")
	# The server is another machine from here on.
	server.remove_from_group(GSGameMapLayers.GROUP)
	var p := Props.new()
	var m := _model(p)
	m.set_brush("crate")
	var id := m.create(Vector3(1, 0, 1), Vector3.FORWARD)
	_check(await _until(func() -> bool: return server.layer.has_item("props", id)), "an admin client's prop reaches the server")
	var _s := server.layer.move("props", id, Vector3(8, 0, 1))
	_check(await _until(func() -> bool: return m.row(id).get("pos", Vector3.ZERO) == Vector3(8, 0, 1)), "the server's edits reach the tab")
	_may["set"] = false
	_said.clear()
	var _r := m.remove_selected()
	_check(await _until(func() -> bool: return client.layer.has_item("props", id) and not _said.is_empty() and m.total() == 1), "a refused delete is put back and said")
	_check(server.layer.has_item("props", id), "and the server keeps the prop")
	m.drop(p)
	cn.free()
	sn.free()


func _wipe(folder: String) -> void:
	if not DirAccess.dir_exists_absolute(folder):
		return
	for d in DirAccess.get_directories_at(folder):
		_wipe(folder.path_join(d))
	for f in DirAccess.get_files_at(folder):
		var _e := DirAccess.remove_absolute(folder.path_join(f))
	var _d := DirAccess.remove_absolute(folder)

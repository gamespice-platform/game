extends Node3D

## What a full layer costs a server: loading it, building its collision, and a physics tick with 64 bodies walking among it, with hull and with exact collision. `-- --props N` sets the size.

const BODIES := 64
const TICKS := 300

var _bodies: Array[CharacterBody3D] = []
var _starts: Array[Vector3] = []


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var count := 1000
	var args := OS.get_cmdline_user_args()
	if args.has("--props"):
		count = int(args[args.find("--props") + 1])
	var layers := GSGameMapLayers.new()
	layers.dir = "user://bench_map_layer"
	layers.save_delay = -1.0
	add_child(layers)
	var ids := PackedStringArray()
	for e: Dictionary in layers.catalogue.search("", ""):
		ids.append(str(e["id"]))
	print("bench: %d catalogue props" % ids.size())
	var side := ceili(sqrt(count))
	var doc := GSGameMapLayer.new("bench")
	for i in count:
		var _p := doc.add_prop(ids[i % ids.size()], Vector3((i % side) * 6.0, 0, (i / side) * 6.0), Vector3(0, i * 37 % 360, 0))
	var _w := GSPaths.write_text(layers.path_of("bench"), doc.to_text())
	var shape := CapsuleShape3D.new()
	for i in BODIES:
		var b := CharacterBody3D.new()
		var c := CollisionShape3D.new()
		c.shape = shape
		b.add_child(c)
		b.position = Vector3((i % 8) * (side / 8) * 6.0 + 3.0, 1.1, (i / 8) * (side / 8) * 6.0 + 3.0)  # between props
		add_child(b)
		_bodies.append(b)
		_starts.append(b.position)
	var bare := await _ticks()
	var t := Time.get_ticks_usec()
	var opened := layers.open("bench")
	var read_ms := (Time.get_ticks_usec() - t) / 1000.0
	var steps := 1
	var worst_step := 0.0
	while layers.props != null and layers.props.building():
		var s := Time.get_ticks_usec()
		var _done := layers.props.build_step(layers.props.frame_ms)
		worst_step = maxf(worst_step, (Time.get_ticks_usec() - s) / 1000.0)
		steps += 1
	var all_ms := (Time.get_ticks_usec() - t) / 1000.0
	_reset()
	var full := await _ticks()
	var exact := Vector2.ZERO
	if layers.props != null:
		layers.props.exact = true
		layers.props.rebuild()
		layers.props.flush()
		_reset()
		exact = await _ticks()
	print("bench: %d props, %d KB on disk, open %.1f ms, with collision %.1f ms, ok %s, cells %d, then %d build frames, worst %.1f ms" % [
		layers.layer.count(), FileAccess.get_file_as_bytes(layers.path_of("bench")).size() / 1024, read_ms, all_ms, opened.ok,
		layers.props.cell_count() if layers.props != null else 0, steps - 1, worst_step])
	print("bench: %d bodies move, mean/worst ms a tick: bare %.3f/%.3f, hulls %.3f/%.3f, exact %.3f/%.3f" % [BODIES, bare.x, bare.y, full.x, full.y, exact.x, exact.y])
	var _r := DirAccess.remove_absolute(layers.path_of("bench"))
	get_tree().quit()


func _reset() -> void:
	for i in _bodies.size():
		_bodies[i].position = _starts[i]


func _ticks() -> Vector2:
	for i in 30:
		await get_tree().physics_frame
	var total := 0
	var worst := 0
	for i in TICKS:
		await get_tree().physics_frame
		var t := Time.get_ticks_usec()
		for k in _bodies.size():
			_bodies[k].velocity = Vector3(5, 0, 0).rotated(Vector3.UP, k + i * 0.02)
			var _hit := _bodies[k].move_and_slide()
		var took := Time.get_ticks_usec() - t
		total += took
		worst = maxi(worst, took)
	return Vector2(total / 1000.0 / TICKS, worst / 1000.0)

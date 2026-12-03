class_name GSGamePerfBench
extends Node

## A solo-client benchmark any game shares: its real client scene offline on a fixed map, mode, bot count and seed, recorded by the client's own GameSpice Profiler, so the report has the same per-system table as a player's `profiler_record`, plus a sidecar of engine numbers (draw calls, objects, physics, tick rate, renderer, adapter). A game's `tools/perf_bench.gd` extends this and sets `client_scene` in `_configure`; the hooks below cover the rest. Run it windowed on a GPU box with the game's `tools/perf_bench.sh` (which execs GameSpice Game's `tools/perf_bench.sh`), not headless: headless has no renderer, so the render cost reads as zero.
## Flags (after `--`): `--map ID --mode ID --bots N --seconds S --warmup S --seed N --out DIR --tag T --profiler record|idle|off --budget MS` (frames over MS become attributed spikes; default 33); every `--key value` pair is also in [member args] (without the dashes) for a subclass's own flags. `--first-use 1` runs the game's `_first_use` hook between the selection and the warm-up: it times each first use (first shot of each weapon, first explosion) with `time_first_use`, and the rows land in the sidecar's `first_use` list, which `gs_game_perf_bench_compare.py` prints per name (A/B: `--ab DIR DIR::--prewarm 0 -- --first-use 1`). A `--map` the game could not load (it fell back to another) quits with code 4 and records nothing, unless `--allow-other-map 1`; the sidecar's `map_loaded` names the map that ran.
## Prints `PERF_REPORT_V1 {json}` (the profiler's perf report v1, whole), `PERF_BENCH_REPORT {json}` (the profiler report without spikes and samples, as the run may be on another box), `PERF_BENCH_SIDECAR {json}` and `PERF_BENCH {json}` (paths and tag).

## The game's client scene (`res://game/x.tscn`). Required.
var client_scene := ""
var map := ""
var mode := ""
var bots := 31
var seconds := 30.0
var warmup := 20.0
var seed_value := 1
var out_dir := "user://perf-bench"
var tag := ""
## What the profiler does during the measured span, to price it: "record" (the default: a recording, as a player's
## `profiler_record`), "idle" (placed, not recording) or "off" (never placed). The sidecar's `frame_ms` is the bench's own
## clock in all three, so `--ab DIR::--profiler off DIR` gives the cost of recording.
var profiler_mode := "record"
## `--first-use 1`: call `_first_use` after the selection and put its `time_first_use` rows in the sidecar.
var first_use := false
var _first_use_rows: Array[Dictionary] = []
## Every `--key value` pair, keyed without the dashes, values as strings.
var args := {}
## Nodes that entered the tree during the measured window: a match that is playing makes thousands (bullets, effects, drops), a dead one almost none; the sidecar's `nodes_added` / `nodes_added_per_tick` let the wrapper flag an INERT run.
var _nodes_added := 0
## Moving things in the window: Node3D subtrees whose root moved more than MOVER_METERS while its parent did not. A game that moves
## its world without making nodes (runners on a course, traps, props) is alive by this count where `nodes_added` reads ~0.
const MOVER_METERS := 1.0
## gs-profiler is a game's addon, not this one's, so it loads by path and is named nowhere.
const PROFILER_SCRIPTS := "res://addons/gs_profiler/runtime/gs_profiler_scripts.gd"
var _movers := 0
var _pos0 := {}
var client: Node = null
var profiler: Node = null
## Per-frame sums while recording, for the sidecar.
var _acc := {}
var _frames := 0
var _steps0 := 0
var _usec0 := 0
var _steps1 := 0
var _usec1 := 0
var _frame_ms := PackedFloat32Array()
## Frames by the physics ticks they ran (the profiler's frame records while recording): {ticks: {frames, ms[], physics, script,
## render, wait, prev_ms, prev_over, systems{name: ms}}}; ticks 3 holds 3 and more. The sidecar's `ticks_hist` says whether slow
## frames are catch-up frames (two or more ticks after a long one) or one tick that cost too much, and which spans filled them.
const HIST_TICKS := 3
const HIST_OVER_MS := 1000.0 / 60.0
var _hist := {}
var _hist_steps := -1
var _hist_prev_ms := 0.0


## Sets `client_scene` and the game's defaults (map, mode, bots) before the flags are read.
func _configure() -> void:
	pass


## Before the client is added: `force_offline`, `offline_bots` and the like. The flags are already parsed.
func _setup_client(c: Node) -> void:
	c.set("force_offline", true)
	c.set("offline_bots", bots)


## After the client is added and its gate is open: pick the map and mode (the way the game's own menu does), warm caches.
## May await. A game that boots straight into `map` needs nothing.
func _select(_game: Object) -> void:
	pass


## After the selection, before the warm-up: start a pilot that drives the player.
func _start_pilot(_game: Object) -> void:
	pass


## With `--first-use 1`, after the selection and before the pilot: use each thing once (equip and fire every weapon, say), each
## wrapped in `await time_first_use(name, action)`. May await.
func _first_use(_game: Object) -> void:
	pass


## Named unit counts for the profiler's `profiler_groups` (`add_counter(name, callable, prefix)`).
func _add_counters(_game: Object) -> void:
	pass


## Just before recording starts and right after it ends: a game's own timers on, then off.
func _record_begin() -> void:
	pass


func _record_end() -> void:
	pass


## `--mesh-census 1`: what every visible mesh instance is (mesh class, material kind, parent class and name), biggest groups first,
## so a draw-call count gets names. `--render-scan 1` puts the draws per material and mesh in the report's render.top_draw.
func mesh_census(top := 30) -> void:
	var groups := {}
	var total := 0
	for node: Node in get_tree().root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if not mi.is_visible_in_tree() or mi.mesh == null:
			continue
		total += 1
		var mat: Material = mi.material_override
		if mat == null and mi.mesh.get_surface_count() > 0:
			mat = mi.mesh.surface_get_material(0)
		var kind := "none"
		if mat is BaseMaterial3D:
			kind = "alpha" if (mat as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED else "opaque"
		elif mat != null:
			kind = mat.get_class()
		var up := mi.get_parent()
		var key := "%s %s surfaces=%d shadow=%d under %s %s" % [mi.mesh.get_class(), kind, mi.mesh.get_surface_count(),
			mi.cast_shadow, up.get_class(), String(up.name).rstrip("0123456789@")]
		groups[key] = int(groups.get(key, 0)) + 1
	var keys := groups.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return groups[a] > groups[b])
	say("mesh census: %d visible mesh instances" % total)
	for k: String in keys.slice(0, top):
		say("census %4d  %s" % [groups[k], k])


## Extra sidecar keys from the game; merged over the engine numbers.
func _sidecar_extra(_game: Object) -> Dictionary:
	return {}


func _ready() -> void:
	_configure()
	var user_args := OS.get_cmdline_user_args()
	for i in range(user_args.size() - 1):
		if not user_args[i].begins_with("--"):
			continue
		var key := user_args[i].substr(2)
		var v := user_args[i + 1]
		args[key] = v
		match key:
			"map": map = v
			"mode": mode = v
			"bots": bots = int(v)
			"seconds": seconds = float(v)
			"warmup": warmup = float(v)
			"seed": seed_value = int(v)
			"out": out_dir = v
			"tag": tag = v
			"profiler": profiler_mode = v
			"first-use": first_use = v == "1" or v == "true"
	if profiler_mode == "off":
		# Before the client loads: it places the profiler itself unless this says no.
		OS.set_environment(preload("../runtime/gs_game_profiler.gd").OFF_ENV, "0")
		OS.set_environment("GS_GAME_PROFILER", "0")
	seed(seed_value)
	_run.call_deferred()


func say(text: String) -> void:
	print("PERF_BENCH_LOG t=%.1f %s" % [Time.get_ticks_msec() / 1000.0, text])


func wait(sec: float) -> void:
	await get_tree().create_timer(sec, true, false, true).timeout


## Shader pipelines the renderer has compiled so far (mesh, surface, draw and specialization), as gs-core's GSHitchLog reads them.
static func pipeline_compiles() -> int:
	return (RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_MESH)
		+ RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SURFACE)
		+ RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_DRAW)
		+ RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SPECIALIZATION))


## Frame times (ms, wall clock between process frames, so render included) of the next `count` frames.
func frame_times(count: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var last := Time.get_ticks_usec()
	for i in count:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		out.append((now - last) / 1000.0)
		last = now
	return out


## Times one first use: the median of `base_frames` frames before as the baseline, then `action` (then `after` at frame `after_at` of the window, a release say), then the worst of the next `frames` frames, its index, the pipelines compiled meanwhile and the
## growth in live resources (a load from disk, a new material). The row {name, base_ms, worst_ms, over_ms, at, compiles, resources}
## goes into the sidecar's `first_use` and is returned. Await it.
func time_first_use(what: String, action: Callable, after := Callable(), after_at := 0, frames := 15, base_frames := 20) -> Dictionary:
	var base := frame_stats(await frame_times(base_frames)).p50 as float
	var compiles0 := pipeline_compiles()
	var resources0 := int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT))
	# `--first-use-prof N` (with the .sh's -d): the N GDScript functions with the most self time over this row's window alone (ms are the window's totals).
	var prof_top := int(args.get("first-use-prof", 0))
	var prof: Variant = _start_profiler() if prof_top > 0 and not _spans_wanted(what) else null
	# `--first-use-spans NAME` (NAME a row name, or 1 for every row): one line per frame of the window with the engine's own
	# counters (script, physics, draw, nodes, resources, compiles), and with -d + `--first-use-prof N` the top script functions
	# of each frame that ran long, so the worst frame gets a name.
	var spans := _spans_wanted(what)
	var frame_prof: Variant = null
	var snap0 := _span_snapshot()
	action.call()
	var ms := PackedFloat32Array()
	var last := Time.get_ticks_usec()
	for i in frames:
		if spans and prof_top > 0:
			frame_prof = _start_profiler()
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		ms.append((now - last) / 1000.0)
		last = now
		if spans:
			var snap := _span_snapshot()
			var funcs := []
			if frame_prof != null:
				funcs = frame_prof.stop(prof_top, 1).get("functions", [])
				frame_prof = null
			say("first_use_span %s f%d %.1f ms | %s | %s" % [what, i, ms[i], _span_line(snap0, snap), JSON.stringify(funcs) if ms[i] > base * 1.6 else ""])
			snap0 = snap
		if i == after_at and after.is_valid():
			after.call()
	if prof != null:
		say("first_use_prof %s %s" % [what, JSON.stringify(prof.stop(prof_top, 1).get("functions", []))])
	var worst := 0.0
	var at := 0
	for i in ms.size():
		if ms[i] > worst:
			worst = ms[i]
			at = i
	var row := {"name": what, "base_ms": snappedf(base, 0.01), "worst_ms": snappedf(worst, 0.01),
		"over_ms": snappedf(maxf(worst - base, 0.0), 0.01), "at": at, "compiles": pipeline_compiles() - compiles0,
		"resources": int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)) - resources0}
	_first_use_rows.append(row)
	say("first_use %s worst %.1f ms (base %.1f) at f%d, %d compiles, %+d resources" % [what, worst, base, at, row.compiles, row.resources])
	return row


## A started script profiler, or null when the game has no gs-profiler or was not started with -d.
func _start_profiler() -> Variant:
	if not ResourceLoader.exists(PROFILER_SCRIPTS):
		return null
	var p: Variant = load(PROFILER_SCRIPTS).new()
	return p if p.start().ok else null


func _spans_wanted(what: String) -> bool:
	var want := str(args.get("first-use-spans", "0"))
	return want == "1" or want == what or want in what.split(" ")


## The counters a span line differences: engine monitors, the render thread's measured time, pipeline compiles.
func _span_snapshot() -> Dictionary:
	var rid := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(rid, true)
	return {
		"proc": Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		"phys": Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		"steps": Engine.get_physics_frames(),
		"draws": int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		"objs": int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)),
		"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		"res": int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)),
		"bodies": int(Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS)),
		"vram": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		"cpu": RenderingServer.viewport_get_measured_render_time_cpu(rid),
		"gpu": RenderingServer.viewport_get_measured_render_time_gpu(rid),
		"compiles": pipeline_compiles(),
	}


func _span_line(a: Dictionary, b: Dictionary) -> String:
	return "proc %.1f phys %.1f steps %d render cpu %.1f gpu %.1f draws %d objs %d bodies %d nodes %+d res %+d vram %+.1f compiles %+d" % [
		b.proc, b.phys, int(b.steps) - int(a.steps), b.cpu, b.gpu, b.draws, b.objs, b.bodies,
		int(b.nodes) - int(a.nodes), int(b.res) - int(a.res), b.vram - a.vram, int(b.compiles) - int(a.compiles)]


## Waits for the client's loading gate (`gate.is_open()`), when it has one.
func wait_gate(limit: float) -> void:
	var t := 0.0
	while t < limit:
		var gate: Variant = client.get("gate")
		if gate == null or (gate as Object).call("is_open"):
			return
		await wait(0.5)
		t += 0.5


## A players() method (FC) or a players Array/Dictionary property (the minigames); 0 if neither.
func _players(game: Object) -> int:
	if game == null:
		return 0
	if game.has_method("players"):
		return (game.call("players") as Array).size()
	var roster: Variant = game.get("players")
	if roster is Array:
		return (roster as Array).size()
	if roster is Dictionary:
		return (roster as Dictionary).size()
	return 0


func _run() -> void:
	if client_scene == "":
		say("client_scene not set (override _configure)")
		get_tree().quit(2)
		return
	client = (load(client_scene) as PackedScene).instantiate()
	_setup_client(client)
	add_child(client)
	await wait_gate(120.0)
	await _select(client.get("game"))
	var game: Object = client.get("game")
	if first_use:
		await _first_use(game)
		say("first use: %d rows" % _first_use_rows.size())
	# A map the game could not load (a worktree without its git-ignored `maps` link, a typo) falls back to another one and
	# benches that instead: refuse it, or an A/B compares two different worlds.
	# `--allow-other-map 1` records it anyway; the sidecar's map_loaded still says which map ran.
	var loaded := _loaded_map(game)
	if map != "" and loaded != "" and loaded != map and not bool(int(args.get("allow-other-map", "0"))):
		say("WRONG MAP: asked for %s, the game is on %s (missing maps link?); not recording" % [map, loaded])
		get_tree().quit(4)
		return
	_start_pilot(game)
	say("map %s (loaded %s) mode %s players %d, warming %.0f s" % [map, loaded, mode, _players(game), warmup])
	await wait(warmup)
	var recording := profiler_mode == "record"
	if not _place_profiler(game):
		get_tree().quit(1)
		return
	# `--script-top N`: the N GDScript functions with the most self time, in the report's script_functions
	# (GameSpice Profiler's profiler_script_top). Needs Godot run with -d (the .sh's -d), which slows scripts: read shares, not ms.
	if args.has("script-top") and profiler != null:
		profiler.config.script_top = int(args["script-top"])
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	if str(args.get("render-scan", "0")) == "1" and profiler != null:
		profiler.config.perf_render_scan = true
	if str(args.get("mesh-census", "0")) == "1":
		mesh_census()
	_record_begin()
	_nodes_added = 0
	get_tree().node_added.connect(_count_node_added)
	_pos0 = _positions()
	_steps0 = Engine.get_physics_frames()
	_usec0 = Time.get_ticks_usec()
	if recording:
		# What this run was, for the perf report (gs-profiler docs/perf-report.md): the Nightly Performance tab groups by these.
		profiler.set_perf_option("map", map)
		profiler.set_perf_option("bots", bots)
		profiler.set_perf_option("tags", {"mode": mode, "tag": tag, "seed": str(seed_value)})
		if profiler.has_signal(&"frame_recorded"):
			_hist_steps = -1
			profiler.connect(&"frame_recorded", _on_profiler_frame)
		var started: GSResult = profiler.start_recording(seconds)
		if not started.ok:
			say("recording did not start: %s" % started.error.message)
			get_tree().quit(1)
			return
	var players0 := _players(game)
	var last := _usec0
	var until := _usec0 + int(seconds * 1000000.0)
	while profiler.is_recording() if recording else Time.get_ticks_usec() < until:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		_frame_ms.append((now - last) / 1000.0)
		last = now
		_sample()
	get_tree().node_added.disconnect(_count_node_added)
	_movers = _count_movers(_pos0)
	_usec1 = last
	_steps1 = Engine.get_physics_frames()
	await get_tree().process_frame
	_record_end()
	if profiler != null and profiler.is_connected(&"frame_recorded", _on_profiler_frame):
		profiler.disconnect(&"frame_recorded", _on_profiler_frame)
	_write_out(game, players0, recording)
	get_tree().quit(0)


## One profiler frame record into the ticks histogram: the window ran the physics steps counted since the last record.
func _on_profiler_frame(rec: Dictionary) -> void:
	var steps := Engine.get_physics_frames()
	var ms := float(rec.get("ms", 0.0))
	if _hist_steps < 0:
		_hist_steps = steps
		_hist_prev_ms = ms
		return
	var k := mini(steps - _hist_steps, HIST_TICKS)
	_hist_steps = steps
	var b: Dictionary = _hist.get(k, {})
	if b.is_empty():
		b = {"frames": 0, "ms": PackedFloat32Array(), "physics": 0.0, "script": 0.0, "render": 0.0, "wait": 0.0,
			"prev_ms": 0.0, "prev_over": 0, "over": 0, "systems": {}}
		_hist[k] = b
	b.frames += 1
	var list: PackedFloat32Array = b.ms
	list.append(ms)
	b.ms = list
	b.physics += float(rec.get("physics", 0.0))
	b.script += float(rec.get("script", 0.0))
	b.render += float(rec.get("render", 0.0))
	b.wait += float(rec.get("wait", 0.0))
	b.prev_ms += _hist_prev_ms
	if _hist_prev_ms > HIST_OVER_MS:
		b.prev_over += 1
	if ms > HIST_OVER_MS:
		b.over += 1
	var sums: Dictionary = b.systems
	var systems: Dictionary = rec.get("systems", {})
	for name: Variant in systems:
		var row: Variant = systems[name]
		sums[name] = float(sums.get(name, 0.0)) + (float((row as Dictionary).get("ms", 0.0)) if row is Dictionary else float(row))
	_hist_prev_ms = ms


## The sidecar's `ticks_hist`: per tick count, frames, share, frame p50/p95, mean phase ms, mean previous frame, the share of
## frames over one tick (16.7 ms) and of frames after one, and the top spans per frame.
func _ticks_hist() -> Dictionary:
	var total := 0
	for k: int in _hist:
		total += int(_hist[k].frames)
	var out := {}
	for k: int in _hist:
		var b: Dictionary = _hist[k]
		var n := maxf(float(b.frames), 1.0)
		var st := frame_stats(b.ms)
		var sums: Dictionary = b.systems
		var names := sums.keys()
		names.sort_custom(func(x: Variant, y: Variant) -> bool: return float(sums[x]) > float(sums[y]))
		var top := {}
		for name: Variant in names.slice(0, 14):
			top[str(name)] = snappedf(float(sums[name]) / n, 0.01)
		out[str(k)] = {"frames": b.frames, "share": snappedf(float(b.frames) / maxf(total, 1), 0.001),
			"p50_ms": st.p50, "p95_ms": st.p95, "max_ms": st.max,
			"physics": snappedf(b.physics / n, 0.01), "physics_per_tick": snappedf(b.physics / n / maxf(k, 1), 0.01),
			"script": snappedf(b.script / n, 0.01), "render": snappedf(b.render / n, 0.01), "wait": snappedf(b.wait / n, 0.01),
			"prev_ms": snappedf(b.prev_ms / n, 0.01), "prev_over": snappedf(float(b.prev_over) / n, 0.001),
			"over": snappedf(float(b.over) / n, 0.001), "systems": top}
	return out


## False (after saying why) when --profiler disagrees with what the client has.
func _place_profiler(game: Object) -> bool:
	profiler = GSRegistry.get_service(&"gs_profiler")
	if profiler == null and profiler_mode != "off":
		profiler = preload("../runtime/gs_game_profiler.gd").add(self)
		say("client has no profiler; placed one")
	if profiler == null and profiler_mode != "off":
		say("gs-profiler is not in this build")
		return false
	if profiler != null and profiler_mode == "off":
		say("--profiler off, but the client placed one")
		return false
	if profiler != null:
		profiler.config.record_dir = out_dir
		profiler.config.keep_recordings = 500
		profiler.config.budget_ms = float(args.get("budget", "33.0"))
		_add_counters(game)
	return true


func _write_out(game: Object, players0: int, recording: bool) -> void:
	var side := _sidecar(game, players0)
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	var path := out_dir.path_join("bench-%s-%s.json" % [profiler_mode, stamp])
	# With no recording the report is the bench's own clock, in the profiler's keys, so the same tools read it.
	var report: Variant = {"frames": _frames, "seconds": side.wall_s, "avg_ms": side.frame_ms.avg, "p50_ms": side.frame_ms.p50,
		"p95_ms": side.frame_ms.p95, "p99_ms": side.frame_ms.p99, "max_ms": side.frame_ms.max, "systems": [], "phases": {}}
	if recording:
		path = profiler.last_saved_path()
		report = JSON.parse_string(FileAccess.get_file_as_string(path))
		if report is Dictionary:
			(report as Dictionary).erase("spikes")
			(report as Dictionary).erase("samples")
	else:
		var _made := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out_dir))
		var rf := FileAccess.open(path, FileAccess.WRITE)
		if rf != null:
			rf.store_string(JSON.stringify(report, " "))
			rf.close()
	var side_path := ProjectSettings.globalize_path(path).get_basename() + ".bench.json"
	var f := FileAccess.open(side_path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(side, " "))
		f.close()
	print("PERF_BENCH_REPORT %s" % JSON.stringify(report))
	if recording and profiler.has_method("last_perf_path") and profiler.last_perf_path() != "":
		# The stable perf report v1, whole, so a caller on another box (tools/perf.sh) gets it from stdout.
		print("PERF_REPORT_V1 %s" % JSON.stringify(JSON.parse_string(FileAccess.get_file_as_string(profiler.last_perf_path()))))
	print("PERF_BENCH_SIDECAR %s" % JSON.stringify(side))
	print("PERF_BENCH %s" % JSON.stringify({"report": ProjectSettings.globalize_path(path), "sidecar": side_path, "tag": tag}))


func _count_node_added(_n: Node) -> void:
	_nodes_added += 1


## Global position of every Node3D in the tree, by instance id.
func _positions() -> Dictionary:
	var out := {}
	for n in get_tree().root.find_children("*", "Node3D", true, false):
		out[n.get_instance_id()] = (n as Node3D).global_position
	return out


## How many Node3D subtrees moved more than MOVER_METERS since `before`, counting each moved subtree once, at its top.
func _count_movers(before: Dictionary) -> int:
	var moved := {}
	for id: int in before:
		var n := instance_from_id(id) as Node3D
		if n != null and n.is_inside_tree() and n.global_position.distance_to(before[id]) > MOVER_METERS:
			moved[id] = n
	var count := 0
	for id: int in moved:
		var p := (moved[id] as Node3D).get_parent_node_3d()
		if p == null or not moved.has(p.get_instance_id()):
			count += 1
	return count


func _add(key: String, v: float) -> void:
	_acc[key] = float(_acc.get(key, 0.0)) + v


func _sample() -> void:
	_frames += 1
	var vp := get_viewport().get_viewport_rid()
	_add("render_cpu_ms", RenderingServer.viewport_get_measured_render_time_cpu(vp) + RenderingServer.get_frame_setup_time_cpu())
	_add("render_gpu_ms", RenderingServer.viewport_get_measured_render_time_gpu(vp))
	_add("draw_calls", Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
	_add("objects", Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME))
	_add("primitives", Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))
	_add("phys_active", Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS))
	_add("phys_pairs", Performance.get_monitor(Performance.PHYSICS_3D_COLLISION_PAIRS))
	_add("phys_islands", Performance.get_monitor(Performance.PHYSICS_3D_ISLAND_COUNT))
	_add("nodes", Performance.get_monitor(Performance.OBJECT_NODE_COUNT))


## Frames recorded so far (for a subclass dividing its own totals).
func frames_recorded() -> float:
	return maxf(_frames, 1.0)


## {avg, p50, p95, p99, max} of frame times in ms, and `fps` from the average.
static func frame_stats(ms: PackedFloat32Array) -> Dictionary:
	if ms.is_empty():
		return {"avg": 0.0, "p50": 0.0, "p95": 0.0, "p99": 0.0, "max": 0.0, "fps": 0.0}
	var sorted := ms.duplicate()
	sorted.sort()
	var sum := 0.0
	for v in sorted:
		sum += v
	var n := sorted.size()
	var avg := sum / n
	return {"avg": snappedf(avg, 0.001), "p50": snappedf(sorted[n / 2], 0.001), "p95": snappedf(sorted[mini(n * 95 / 100, n - 1)], 0.001),
		"p99": snappedf(sorted[mini(n * 99 / 100, n - 1)], 0.001), "max": snappedf(sorted[n - 1], 0.001), "fps": snappedf(1000.0 / maxf(avg, 0.001), 0.01)}


## The id of the map the game is on: `game.map` as an object with an `id` method or property, or a String; "" if unknown.
func _loaded_map(game: Object) -> String:
	if game == null:
		return ""
	var m: Variant = game.get("map")
	if m is String or m is StringName:
		return String(m)
	if m is Object and m != null:
		var o := m as Object
		if o.has_method("id"):
			return String(o.call("id"))
		if "id" in o:
			return String(o.get("id"))
	return ""


## Engine numbers the per-system table does not hold: renderer, physics server, host.
func _sidecar(game: Object, players0: int) -> Dictionary:
	var n := frames_recorded()
	var per_frame := {}
	for k: String in _acc:
		per_frame[k] = snappedf(float(_acc[k]) / n, 0.001)
	var size := get_viewport().get_visible_rect().size
	var wall_s := maxf(_usec1 - _usec0, 1.0) / 1000000.0
	var ticks := _steps1 - _steps0
	# Ticks real time asked for and the engine's step cap dropped: the game ran that much slower than the clock.
	var dropped := maxf(Engine.physics_ticks_per_second * wall_s - ticks, 0.0)
	var side := {
		"map": map, "mode": mode, "bots": bots, "seed": seed_value, "seconds": seconds, "warmup": warmup,
		"tag": tag, "players": players0,
		"host": OS.get_environment("HOSTNAME") if OS.get_environment("HOSTNAME") != "" else OS.get_environment("HOST"),
		"display": DisplayServer.get_name(), "adapter": RenderingServer.get_video_adapter_name(),
		"renderer": RenderingServer.get_current_rendering_method(), "window": [size.x, size.y],
		"vsync": DisplayServer.window_get_vsync_mode(), "cpu": OS.get_processor_name(), "threads": OS.get_processor_count(),
		"physics_engine": str(ProjectSettings.get_setting("physics/3d/physics_engine", "")),
		"tick_hz": Engine.physics_ticks_per_second, "frames": _frames,
		"ticks_per_frame": snappedf(float(ticks) / n, 0.001),
		"ticks_per_sec": snappedf(ticks / wall_s, 0.01), "wall_s": snappedf(wall_s, 0.001), "ticks": ticks,
		"dropped_ticks": int(round(dropped)), "dropped_per_sec": snappedf(dropped / wall_s, 0.01),
		"profiler": profiler_mode, "frame_ms": frame_stats(_frame_ms),
		"per_frame": per_frame,
		"first_use": _first_use_rows,
		"nodes_added": _nodes_added, "nodes_added_per_tick": snappedf(float(_nodes_added) / maxf(ticks, 1.0), 0.001),
		"movers": _movers, "map_loaded": _loaded_map(game),
		"ticks_hist": _ticks_hist(),
	}
	if game != null and game.get("mode") != null:
		side["mode"] = String(game.get("mode").id)
	GSGameGpuMem.merge_into(side)
	side.merge(_sidecar_extra(game), true)
	return side

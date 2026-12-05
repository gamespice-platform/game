extends Node

## Server tick probe any game shares (tools/gs_game_frozen_bench.sh runs it): loads `--probe-scene res://x.tscn` (or `=res://x.tscn`) beside itself
## (the scene's own arguments pass through), waits `--probe-warmup S`, measures `--probe-seconds S` and prints one line
##   TICK_PROBE {"ticks", "tick_hz", "tick_ms": {p50,p95,p99,mean,max}, "script_ms": {...}, "frame_ms": {...},
##              "max_step_ms": {...}, "cpu_ms_per_tick", "cpu_pct", "rss_mb", "rss_peak_mb", "seconds", "scene", "engine"}
## Wall clock of each tick, stamped by two nodes: a helper first in the physics order stamps the start, the probe (last) stamps
## the end of the scripts. script_ms is that span (every _physics_process); tick_ms runs from the start to whichever comes next,
## the following tick's start or the idle frame's start, so it adds the physics server step (Jolt) and its sync. frame_ms is the
## idle frame (first _process to the last). max_step_ms is Performance.TIME_PHYSICS_PROCESS sampled once a second: the engine
## resets it each second, so it is the worst step of that second, not a per-tick cost (do not read it as one).
## cpu_ms_per_tick is the process CPU time (all threads: Jolt, workers, gs-sim) from /proc/self/stat over the window, divided by
## the ticks run, so it also counts work outside the timed spans. Exit 0 with a line, 1 when no tick ran, 2 on bad arguments.
## Self-contained on purpose (no class_name, no other addon): the harness copies it into a checkout that predates it (an old tag).

var _scene := ""
var _warmup := 20.0
var _seconds := 60.0
## --probe-seed N: seed() the global generator (randi, randf, shuffle) before the scene loads; -1 leaves it. A RandomNumberGenerator the game makes itself is not reached.
var _seed := -1
var _ticks: PackedFloat64Array = []
var _frames: PackedFloat64Array = []
var _scripts: PackedFloat64Array = []
var _max_steps: PackedFloat64Array = []
## Start of the tick or idle frame being timed (0 = none open); set by the _Stamp helper, which runs first in both orders.
var _tick_start := 0
var _frame_start := 0
var _max_next_usec := 0
var _measuring := false
var _done := false
var _t0_usec := 0
var _cpu0 := 0.0
var _rss_peak := 0.0
var _rss_next_usec := 0


func _ready() -> void:
	# Each option as `--key value` or `--key=value` (gpu.sh's release mode drops every bare res://*.tscn argument, so the
	# harness passes --probe-scene=res://x.tscn as one token).
	var args := OS.get_cmdline_user_args()
	for i in args.size():
		var key: String = args[i]
		var value := ""
		if key.begins_with("--probe-") and key.contains("="):
			value = key.get_slice("=", 1)
			key = key.get_slice("=", 0)
		elif i + 1 < args.size():
			value = args[i + 1]
		match key:
			"--probe-scene": _scene = value
			"--probe-warmup": _warmup = value.to_float()
			"--probe-seconds": _seconds = value.to_float()
			"--probe-seed": _seed = value.to_int()
	if _scene == "" or not ResourceLoader.exists(_scene):
		printerr("TICK_PROBE_ERROR no --probe-scene or it does not exist: %s" % _scene)
		get_tree().quit(2)
		return
	# Last in the tree's processing order, so a tick's own work has run before it is read.
	process_priority = 1 << 30
	process_physics_priority = 1 << 30
	var stamp := _Stamp.new()
	stamp.on_tick = _tick_begin
	stamp.on_frame = _frame_begin
	stamp.process_priority = -(1 << 30)
	stamp.process_physics_priority = -(1 << 30)
	add_child(stamp)
	if _seed >= 0:
		seed(_seed)
	var packed: PackedScene = load(_scene)
	var inst := packed.instantiate()
	get_tree().root.add_child.call_deferred(inst)
	_set_current.call_deferred(inst)
	get_tree().create_timer(_warmup, true, false, true).timeout.connect(_begin)


func _set_current(inst: Node) -> void:
	get_tree().current_scene = inst


func _begin() -> void:
	_ticks.clear()
	_frames.clear()
	_scripts.clear()
	_max_steps.clear()
	_tick_start = 0
	_frame_start = 0
	_t0_usec = Time.get_ticks_usec()
	_cpu0 = _cpu_seconds()
	_measuring = true
	get_tree().create_timer(_seconds, true, false, true).timeout.connect(_finish)


## Called by _Stamp first in each physics tick: closes the previous tick (its physics server step ran in between) and opens this one.
func _tick_begin(now: int) -> void:
	_close_tick(now)
	_tick_start = now


## Called by _Stamp first in each idle frame: closes the last tick of the frame and opens the frame.
func _frame_begin(now: int) -> void:
	_close_tick(now)
	_frame_start = now


func _close_tick(now: int) -> void:
	if _tick_start != 0 and _measuring:
		var _a := _ticks.append((now - _tick_start) / 1000.0)
	_tick_start = 0


func _physics_process(_delta: float) -> void:
	if not _measuring or _tick_start == 0:
		return
	var now := Time.get_ticks_usec()
	var _a := _scripts.append((now - _tick_start) / 1000.0)
	if now >= _rss_next_usec:
		_rss_next_usec = now + 1000000
		_rss_peak = maxf(_rss_peak, _rss_mb())
	if now >= _max_next_usec:
		_max_next_usec = now + 1000000
		var _b := _max_steps.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)


func _process(_delta: float) -> void:
	if _measuring and _frame_start != 0:
		var _a := _frames.append((Time.get_ticks_usec() - _frame_start) / 1000.0)
	_frame_start = 0


func _finish() -> void:
	if _done:
		return
	_done = true
	_measuring = false
	var wall := (Time.get_ticks_usec() - _t0_usec) / 1.0e6
	var cpu := _cpu_seconds() - _cpu0
	var n := _scripts.size()
	var rss := _rss_mb()
	var out := {
		"scene": _scene, "seconds": snappedf(wall, 0.01), "ticks": n,
		"tick_hz": snappedf(n / wall, 0.01) if wall > 0.0 else 0.0,
		"tick_ms": _stats(_ticks), "script_ms": _stats(_scripts), "frame_ms": _stats(_frames),
		"max_step_ms": _stats(_max_steps),
		"cpu_ms_per_tick": snappedf(cpu * 1000.0 / n, 0.001) if n > 0 and cpu >= 0.0 else -1.0,
		"cpu_pct": snappedf(cpu * 100.0 / wall, 0.1) if wall > 0.0 and cpu >= 0.0 else -1.0,
		"rss_mb": snappedf(rss, 0.1), "rss_peak_mb": snappedf(maxf(_rss_peak, rss), 0.1),
		"engine": Engine.get_version_info().get("string", ""),
		"debug_build": OS.is_debug_build(), "seed": _seed,
	}
	print("TICK_PROBE " + JSON.stringify(out))
	get_tree().quit(0 if n > 0 else 1)


static func _stats(a: PackedFloat64Array) -> Dictionary:
	if a.is_empty():
		return {"p50": 0.0, "p95": 0.0, "p99": 0.0, "mean": 0.0, "max": 0.0}
	var s := a.duplicate()
	s.sort()
	var sum := 0.0
	for v in s:
		sum += v
	var at := func(q: float) -> float: return snappedf(s[mini(s.size() - 1, int(q * (s.size() - 1) + 0.5))], 0.001)
	return {"p50": at.call(0.5), "p95": at.call(0.95), "p99": at.call(0.99),
		"mean": snappedf(sum / s.size(), 0.001), "max": snappedf(s[s.size() - 1], 0.001)}


## Process CPU seconds (user + system, every thread) from /proc/self/stat; -1 where there is no /proc.
static func _cpu_seconds() -> float:
	var f := FileAccess.open("/proc/self/stat", FileAccess.READ)
	if f == null:
		return -1.0
	# get_line, not get_as_text: a /proc file reports length 0, so get_as_text returns "".
	var line := f.get_line()
	# Fields after the parenthesised command name; utime and stime are fields 14 and 15 (1-based).
	var rest := line.substr(line.rfind(")") + 2).split(" ")
	if rest.size() < 13:
		return -1.0
	return (rest[11].to_float() + rest[12].to_float()) / 100.0


static func _rss_mb() -> float:
	var f := FileAccess.open("/proc/self/status", FileAccess.READ)
	if f == null:
		return OS.get_static_memory_usage() / 1048576.0
	while not f.eof_reached():
		var line := f.get_line()
		if line.begins_with("VmRSS:"):
			return line.split(":")[1].strip_edges().split(" ")[0].to_float() / 1024.0
	return 0.0


## First in both processing orders; hands the probe the start of each tick and idle frame.
class _Stamp:
	extends Node
	var on_tick: Callable
	var on_frame: Callable

	func _physics_process(_delta: float) -> void:
		on_tick.call(Time.get_ticks_usec())

	func _process(_delta: float) -> void:
		on_frame.call(Time.get_ticks_usec())

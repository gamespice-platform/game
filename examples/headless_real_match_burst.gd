extends Node

## Real-match's first-person burst (qa/gs_game_real_match_burst.gd): a 0.36 s swing driven by _process(delta) is filmed as a 60 fps
## filmstrip, on a fast run and on a run of slow (50 ms) frames, as a capture whose frames are slower than the burst fps is (the GPU boxes run a fixed 60 fps, so there the scale is 1): at least 30 of 36 frames, at
## least 18 inside the swing, phases strictly rising, an even 1/60 s gap, and the time scale and physics step cap put back after.

const Burst := preload("res://addons/gs_game/qa/gs_game_real_match_burst.gd")
const SWING := 0.36


## A swing the way a view arm plays one: its phase advances with the process delta.
class Swing extends Node:
	var t := 0.0
	var started := false

	func _process(delta: float) -> void:
		if started:
			t += delta


## Makes every frame take about [param ms] real milliseconds (a slow GPU box).
class Slow extends Node:
	var ms := 50

	func _process(_delta: float) -> void:
		OS.delay_msec(ms)


var _passed := 0
var _failed := 0


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok    %s" % what)
	else:
		_failed += 1
		print("  FAIL  %s" % what)


func _ready() -> void:
	_pure()
	await _film("fast frames", 0)
	await _film("slow 50 ms frames", 50)
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _pure() -> void:
	_check(Burst.is_burst_action(&"arena_bash") and Burst.is_burst_action(&"fire") and Burst.is_burst_action(&"arena_reload"),
		"a press of fire, reload or bash starts a burst")
	_check(not Burst.is_burst_action(&"arena_aim") and not Burst.is_burst_action(&"jump"), "aim and jump do not")
	_check(Burst.scale_for(1.0 / 60.0, 0.005) == 1.0, "a fast frame is not sped up")
	_check(is_equal_approx(Burst.scale_for(1.0 / 60.0, 0.2), 1.0 / 12.0), "a 0.2 s frame is slowed to one 60 fps step")
	_check(Burst.scale_for(0.01, 1e9) > 0.0, "the time scale is never 0")
	var steady := PackedFloat32Array([0.38, 0.38, 0.37, 0.37, 0.36, 0.36])
	_check(Burst.flashes(steady).is_empty(), "a steady burst has no flash")
	var grey := PackedFloat32Array([0.38, 0.37, 0.37, 0.75, 0.37, 0.36])
	_check(Array(Burst.flashes(grey)) == [3], "a one-frame grey screen is a flash (frame 3)")
	_check(Array(Burst.flashes(PackedFloat32Array([0.5, 0.5, 0.1, 0.5]))) == [2], "a one-frame black screen is a flash")
	_check(Burst.flashes(PackedFloat32Array([0.38, 0.38, 0.75, 0.75, 0.75])).is_empty(), "a cut to a brighter view that stays is no flash")
	_check(Burst.flashes(PackedFloat32Array([0.9, 0.3, 0.3])).is_empty(), "the first and last frames are never a flash")
	var img := Image.create(64, 36, false, Image.FORMAT_RGB8)
	img.fill(Color(0.5, 0.5, 0.5))
	_check(absf(Burst.luma(img) - 0.5) < 0.01, "a mid-grey frame's luminance is 0.5 (%.3f)" % Burst.luma(img))
	_check(Burst.luma(null) < 0.0, "no image has no luminance")
	const RM := preload("res://addons/gs_game/qa/gs_game_real_match.gd")
	var rm: SceneTree = RM.new()
	rm.burst_clips = PackedStringArray(["knife"])
	_check(rm._is_burst_clip(null, "knife") and rm._is_burst_clip(null, "knife@bash"), "the knife and its actions are burst clips")
	_check(not rm._is_burst_clip(null, "ak47"), "a gun is not by default")
	rm.burst_clips = PackedStringArray(["all"])
	_check(rm._is_burst_clip(null, "ak47@reload"), "--burst-clips=all films every clip")
	rm.free()


func _film(what: String, slow_ms: int) -> void:
	var slow: Slow = null
	if slow_ms > 0:
		slow = Slow.new()
		slow.ms = slow_ms
		add_child(slow)
	var swing := Swing.new()
	add_child(swing)
	for _i in 3:
		await get_tree().process_frame
	var scale0 := Engine.time_scale
	var steps0 := Engine.max_physics_steps_per_frame
	swing.started = true
	var phases: Array[float] = []
	var shoot := func(_k: int) -> void: phases.append(swing.t)
	var r := await Burst.capture(get_tree(), Burst.FRAMES, Burst.FPS, 0.0, shoot)
	var step := 1.0 / Burst.FPS
	print("  %s: %d frames, span %.3f s, gaps %.4f-%.4f, scale %.3f, physics %.3f" % [what, r.frames, r.span, r.gap_min, r.gap_max,
		r.scale, r.physics_span])
	_check(int(r.frames) >= 30 and phases.size() == int(r.frames), "%s: at least 30 of 36 frames, one shot each" % what)
	var inside := 0
	var rising := true
	for k in phases.size():
		if phases[k] <= SWING:
			inside += 1
		if k > 0 and phases[k] <= phases[k - 1]:
			rising = false
	_check(inside >= 18, "%s: at least 18 frames inside the 0.36 s swing (%d)" % [what, inside])
	_check(rising, "%s: the swing's phase rises on every frame" % what)
	var mean := (phases[-1] - phases[0]) / maxf(phases.size() - 1, 1) if phases.size() > 1 else 0.0
	_check(absf(mean - step) <= step * 0.2, "%s: the mean gap is 1/60 s (%.4f)" % [what, mean])
	_check(float(r.gap_min) >= step * 0.5, "%s: no near-duplicate frame (smallest gap %.4f)" % [what, r.gap_min])
	_check(Burst.whole(r, 30, 0.45), "%s: a whole burst (span >= 0.45 s, no gap over two steps)" % what)
	_check(absf(float(r.physics_span) - float(r.span)) <= 0.1, "%s: physics ran the same game time" % what)
	_check(Engine.time_scale == scale0 and Engine.max_physics_steps_per_frame == steps0, "%s: time scale and step cap put back" % what)
	if slow_ms > 0:
		_check(float(r.scale) < 0.6, "%s: the engine was slowed (%.3f)" % [what, r.scale])
	swing.queue_free()
	if slow:
		slow.queue_free()
	await get_tree().process_frame

extends RefCounted

## The real match's first-person burst (docs/real-match.md#the-first-person-burst): after a press of a burst clip, the first-person view is
## shot at --burst-fps (60) for --burst-frames frames of game time, so a 0.36 s knife swing is a filmstrip of about 22 frames and not one
## still. The capture runs at a fixed 60 fps (the outer visual_qa script's --fps 60 overrides the wrapper's --fps 5), so a drawn frame is
## already one burst step; when frames are slower than that (an unfixed run, or a fixed fps below the burst fps) the engine's time is slowed
## (Engine.time_scale) until a drawn frame is one burst step; on a fast box (headless) frames are skipped until a step has passed. Physics
## follows the scaled delta (a fixed-fps run has no step cap; an unfixed one gets its cap raised), and both are put back after.
## Preloaded by path (no class_name: a new one breaks every consumer until it is re-imported). Tool-only: no API level.

const FPS := 60
const FRAMES := 36
## Presses per clip that get a burst (the first ones): two knife swings are 72 frames, about 1.2 s of capture at the fixed 60 fps.
const COUNT := 2
## Action names a press of which starts a burst (by suffix): the family's fire, and FC's reload and bash.
const ACTIONS: Array[String] = ["fire", "reload", "bash", "melee", "attack"]


## Measures each frame's game time and unscaled time; last in the tree's process order, and says when the frame's process is over
## (headless has no frame_post_draw; process_frame comes before the frame's _process calls, so a time scale set there would land a
## frame late and a shot would show the frame before).
class Probe extends Node:
	signal ticked
	## Game seconds since the probe started (the sum of scaled process deltas), and physics seconds (scaled physics deltas).
	var game := 0.0
	var physics := 0.0
	## The last frame's unscaled delta (seconds): what the next frame's time scale is set from.
	var raw := 0.0

	func _init() -> void:
		process_priority = 2147483647
		process_physics_priority = 2147483647
		name = "RealMatchBurstProbe"

	func _process(delta: float) -> void:
		game += delta
		var s := Engine.time_scale
		raw = delta / s if s > 0.0 else delta
		ticked.emit()

	func _physics_process(delta: float) -> void:
		physics += delta


## A one-frame flash (FC knife burst 2026-12-18: one frame of 36 was a whole grey/white screen at +200 ms): a frame whose mean
## luminance (0-1) jumps at least this far from both neighbours, the same way, while they stay together. A swing, a cut or a
## muzzle flash moves the mean a few hundredths a frame; that grey frame moved it 0.38.
const FLASH_JUMP := 0.15
## The size a frame is shrunk to before its mean luminance is taken (cheap, and blind to a small spark).
const LUMA_SIZE := Vector2i(32, 18)


## The mean luminance (Rec. 601, 0-1) of [param img], shrunk to [constant LUMA_SIZE]; -1 for an empty image.
static func luma(img: Image) -> float:
	if img == null or img.is_empty():
		return -1.0
	var small := img.duplicate() as Image
	if small.is_compressed():
		var _d := small.decompress()
	small.convert(Image.FORMAT_RGB8)
	small.resize(LUMA_SIZE.x, LUMA_SIZE.y, Image.INTERPOLATE_BILINEAR)
	var sum := 0.0
	for y in LUMA_SIZE.y:
		for x in LUMA_SIZE.x:
			var c := small.get_pixel(x, y)
			sum += 0.299 * c.r + 0.587 * c.g + 0.114 * c.b
	return sum / float(LUMA_SIZE.x * LUMA_SIZE.y)


## The frames of [param lumas] that are a one-frame flash: brighter (or darker) than both neighbours by at least [param jump]. The
## first and last frames have one neighbour and are never counted; a frame with no luminance (-1) is skipped with its neighbours.
static func flashes(lumas: PackedFloat32Array, jump: float = FLASH_JUMP) -> PackedInt32Array:
	var out := PackedInt32Array()
	for k in range(1, lumas.size() - 1):
		var a := lumas[k - 1]
		var b := lumas[k]
		var c := lumas[k + 1]
		if a < 0.0 or b < 0.0 or c < 0.0:
			continue
		if (b - a >= jump and b - c >= jump) or (a - b >= jump and c - b >= jump):
			out.append(k)
	return out


## Whether [param action] is one whose press starts a burst.
static func is_burst_action(action: StringName) -> bool:
	var n := String(action)
	for a in ACTIONS:
		if n.ends_with(a):
			return true
	return false


## The time scale that makes a frame of [param raw] unscaled seconds one [param step] of game time: never above 1 (a fast frame is not
## sped up, the burst waits more frames instead) and never 0.
static func scale_for(step: float, raw: float) -> float:
	if raw <= step or raw <= 0.0:
		return 1.0
	return maxf(step / raw, 0.0001)


## Shoots [param frames] frames, one per [param fps] step of game time, with [param shoot] (called with the frame index after the frame
## is drawn; headless has no draw, so after the frame). [param capture_fps] is the run's fixed fps (0: measured each frame). Returns
## {frames, want, fps, step, span (game seconds from the start to the last shot), physics_span, times (each shot's game time), gap_min,
## gap_max, scale (the slowest time scale used)}. Engine.time_scale and max_physics_steps_per_frame are as they were after it.
static func capture(tree: SceneTree, frames: int, fps: int, capture_fps: float, shoot: Callable) -> Dictionary:
	var step := 1.0 / float(maxi(fps, 1))
	var scale0 := Engine.time_scale
	var steps0 := Engine.max_physics_steps_per_frame
	var probe := Probe.new()
	tree.root.add_child(probe)
	var raw := 1.0 / capture_fps if capture_fps > 0.0 else tree.root.get_process_delta_time() / maxf(scale0, 0.0001)
	var headless := DisplayServer.get_name() == "headless"
	var times: Array[float] = []
	var slowest := 1.0
	var next_at := step
	var waited := 0
	# Bounded by game time (four times the burst), not frames: a headless frame can be far shorter than a step.
	var limit := step * float(frames + 2) * 4.0
	while times.size() < frames and probe.game < limit and waited < frames * 100000:
		# Aim this frame at the next shot's game time, not at one step: a frame that ran long or short is made up by the next one.
		var s := scale_for(maxf(next_at - probe.game, step * 0.05), raw)
		slowest = minf(slowest, s)
		Engine.time_scale = s
		# A frame of raw seconds runs raw * ticks physics steps; an unfixed run caps them, so the cap must let them all run.
		Engine.max_physics_steps_per_frame = maxi(steps0, ceili(raw * Engine.physics_ticks_per_second) + 2)
		if headless:
			await probe.ticked
		else:
			await RenderingServer.frame_post_draw
		waited += 1
		if capture_fps <= 0.0 and probe.raw > 0.0:
			raw = probe.raw
		# Half a step early counts: a scaled frame lands on the step give or take float error, a fast one within a frame of it.
		if probe.game + step * 0.5 >= next_at:
			times.append(probe.game)
			await shoot.call(times.size() - 1)
			# A frame that overran the next step too skips it: a near-duplicate frame reads as a freeze on the sheet.
			next_at += step
			while next_at <= probe.game + step * 0.5:
				next_at += step
	Engine.time_scale = scale0
	Engine.max_physics_steps_per_frame = steps0
	var out := {"frames": times.size(), "want": frames, "fps": fps, "step": step, "span": times[-1] if not times.is_empty() else 0.0,
		"physics_span": probe.physics, "times": times, "scale": slowest}
	var gaps := PackedFloat32Array()
	for k in range(1, times.size()):
		gaps.append(times[k] - times[k - 1])
	out["gap_min"] = Array(gaps).min() if not gaps.is_empty() else 0.0
	out["gap_max"] = Array(gaps).max() if not gaps.is_empty() else 0.0
	probe.queue_free()
	return out


## Whether a capture result is a whole burst: every frame shot, spanning at least [param min_span] game seconds, no gap over two steps.
static func whole(r: Dictionary, min_frames: int, min_span: float) -> bool:
	return int(r.get("frames", 0)) >= min_frames and float(r.get("span", 0.0)) >= min_span \
		and float(r.get("gap_max", 0.0)) <= float(r.get("step", 0.0)) * 2.0 + 0.0001


## Multiples of the melee wait per frame: a fixed wait caught every swing at its raised peak, so a 4 fps sheet read as a knife parked
## high for seconds (FC knife round 5). Frame [param i] waits [param wait] times PHASES[i % size], spreading the samples over the whole swing.
const MELEE_PHASES: Array[float] = [1.0, 2.0, 3.0, 0.5, 4.0, 1.5]


## The seconds to wait between the fire press and the first-person shot of frame [param i]: [param wait] scaled by that frame's phase for
## a melee clip, else none; never negative.
static func melee_delay(is_melee: bool, wait: float, i: int = 0) -> float:
	return maxf(wait, 0.0) * MELEE_PHASES[posmod(i, MELEE_PHASES.size())] if is_melee else 0.0

extends RefCounted

## The non-smooth animation detector (docs/visual-qa.md, "Avatar, animation and view-model checks"): per-bone turns between sampled
## frames flag pops (a frame off the path its neighbours draw), snaps (one step far faster than both neighbours), speed over a cap and
## missing bones. Limits are flat keys of a GSClipMetrics.limits_for file, each 0 = off. Preloaded by path, no class_name. Tool-only.

const DEFAULTS := {
	"smooth_pop_deg": 12.0,
	"smooth_snap_ratio": 5.0,
	"smooth_snap_min_deg": 6.0,
	"smooth_max_dps": 0.0,
	"smooth_pops_allowed": 0,
	"smooth_fast_tolerance": 2.0,
	"fast": false,
	"loop": false,
	"bones": [],
	"ignore_bones": [],
}


## DEFAULTS under [param limits], with the degree limits scaled by smooth_fast_tolerance when the clip says "fast": true (a swing,
## a recoil kick: quick on purpose, still smooth).
# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func settings(limits: Dictionary) -> Dictionary:
	var lim := DEFAULTS.duplicate()
	lim.merge(limits, true)
	var tol := float(lim["smooth_fast_tolerance"])
	if bool(lim["fast"]) and tol > 0.0:
		for key in ["smooth_pop_deg", "smooth_snap_ratio", "smooth_snap_min_deg", "smooth_max_dps"]:
			lim[key] = float(lim[key]) * tol
	return lim


## Samples [param clip] of [param player] every 1 / [param fps] s over its length: one Array of bone pose rotations per frame.
static func sample(player: AnimationPlayer, clip: String, skeleton: Skeleton3D, fps: float) -> Array:
	var poses: Array = []
	if player == null or skeleton == null or fps <= 0.0 or not player.has_animation(clip):
		return poses
	var length := player.get_animation(clip).length
	player.play(clip)
	for i in maxi(1, roundi(length * fps) + 1):
		player.seek(minf(float(i) / fps, length), true)
		var pose: Array = []
		for b in skeleton.get_bone_count():
			pose.append(skeleton.get_bone_pose_rotation(b))
		poses.append(pose)
	player.stop()
	return poses


## The bones [param anim]'s tracks drive that [param skeleton] does not have (a renamed or dropped bone: that part never moves).
static func track_bones(anim: Animation, skeleton: Skeleton3D) -> PackedStringArray:
	var out := PackedStringArray()
	if anim == null or skeleton == null:
		return out
	for t in anim.get_track_count():
		var path := anim.track_get_path(t)
		if path.get_subname_count() == 0:
			continue
		var bone := String(path.get_subname(0))
		if skeleton.find_bone(bone) < 0 and not out.has(bone):
			out.append(bone)
	return out


## The check rows ({check, pass, value, limit, note}) of [param poses] (Quaternion per bone, in [param names] order) at [param fps]:
## smooth_pop, smooth_snap, smooth_speed, smooth_bones. [param untracked] lists bones the rig lacks. [param lead] is the pose one
## frame before the first ([code]lead_pose[/code]): with it frame 1 is judged like every later step; without it that side counts as still.
# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func evaluate(poses: Array, names: PackedStringArray, fps: float, limits: Dictionary, untracked := PackedStringArray(), lead: Array = []) -> Array[Dictionary]:
	var lim := settings(limits)
	var bones := _checked(names, lim)
	var frames := _frames(poses, bool(lim["loop"]))
	var rows: Array[Dictionary] = []
	rows.append(_pops(frames, bones, names, lim))
	rows.append(_snaps(frames, bones, names, lim, lead))
	rows.append(_speed(frames, bones, names, fps, lim))
	rows.append(_bones(poses, names, lim, untracked))
	return rows


# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func _checked(names: PackedStringArray, lim: Dictionary) -> Array[int]:
	var out: Array[int] = []
	var ignore: Array = lim["ignore_bones"]
	for i in names.size():
		if not ignore.has(names[i]):
			out.append(i)
	return out


# The frames compared, with the first appended after the last for a looping clip (its seam is one more step).
static func _frames(poses: Array, loop: bool) -> Array:
	var out := poses.duplicate()
	if loop and poses.size() > 2:
		out.append(poses[0])
	return out


# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func _angle(frames: Array, i: int, j: int, b: int) -> float:
	var a: Array = frames[i]
	var c: Array = frames[j]
	if b >= a.size() or b >= c.size():
		return 0.0
	return rad_to_deg((a[b] as Quaternion).angle_to(c[b] as Quaternion))


# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func _row(check: String, count: int, allowed: int, worst: String, limit: String) -> Dictionary:
	return {"check": check, "pass": count <= allowed, "value": str(count), "limit": str(allowed), "note": worst + " (limit " + limit + ")"}


# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func _skip(check: String, why: String) -> Dictionary:
	return {"check": check, "pass": true, "skip": true, "value": "-", "limit": "-", "note": why}


# A pop: frame k sits more than smooth_pop_deg off the midpoint of k-1 and k+1. Constant-speed motion, however fast, sits on it;
# a one-frame spike or a step does not.
# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func _pops(frames: Array, bones: Array[int], names: PackedStringArray, lim: Dictionary) -> Dictionary:
	var limit := float(lim["smooth_pop_deg"])
	if limit <= 0.0 or frames.size() < 3:
		return _skip("smooth_pop", "off" if limit <= 0.0 else "under 3 frames")
	var count := 0
	var worst := [0.0, "", 0]
	for k in range(1, frames.size() - 1):
		var hit := false
		for b in bones:
			var before: Array = frames[k - 1]
			var after: Array = frames[k + 1]
			var now: Array = frames[k]
			if b >= before.size() or b >= after.size() or b >= now.size():
				continue
			var mid := (before[b] as Quaternion).slerp(after[b] as Quaternion, 0.5)
			var off := rad_to_deg(mid.angle_to(now[b] as Quaternion))
			hit = hit or off > limit
			if off > float(worst[0]):
				worst = [off, names[b], k]
		count += 1 if hit else 0
	return _row("smooth_pop", count, int(lim["smooth_pops_allowed"]), "frames; worst %s %.1f deg at frame %d" % [worst[1], worst[0], worst[2]], "%.1f deg" % limit)


# A snap: one step turns over smooth_snap_ratio times the larger of the steps beside it (and over smooth_snap_min_deg), a jump in an
# otherwise slow motion.
# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func _snaps(frames: Array, bones: Array[int], names: PackedStringArray, lim: Dictionary, lead: Array = []) -> Dictionary:
	var ratio := float(lim["smooth_snap_ratio"])
	var floor_deg := float(lim["smooth_snap_min_deg"])
	if ratio <= 0.0 or frames.size() < 3:
		return _skip("smooth_snap", "off" if ratio <= 0.0 else "under 3 frames")
	var count := 0
	var worst := [0.0, "", 0]
	for s in frames.size() - 1:
		var hit := false
		for b in bones:
			var step := _angle(frames, s, s + 1, b)
			if step <= floor_deg:
				continue
			var side := maxf(_angle(frames, s - 1, s, b) if s > 0 else _lead_step(lead, frames[0], b), _angle(frames, s + 1, s + 2, b) if s + 2 < frames.size() else 0.0)
			if step > ratio * side:
				hit = true
				if step > float(worst[0]):
					worst = [step, names[b], s + 1]
		count += 1 if hit else 0
	return _row("smooth_snap", count, int(lim["smooth_pops_allowed"]), "steps; worst %s %.1f deg into frame %d" % [worst[1], worst[0], worst[2]], "%.1fx neighbours, over %.1f deg" % [ratio, floor_deg])


# The step from [param lead] (the pose before the first frame, or empty) into [param first] for bone [param b]; 0 without one.
static func _lead_step(lead: Array, first: Array, b: int) -> float:
	if b >= lead.size() or b >= first.size():
		return 0.0
	return rad_to_deg((lead[b] as Quaternion).angle_to(first[b] as Quaternion))


# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func _speed(frames: Array, bones: Array[int], names: PackedStringArray, fps: float, lim: Dictionary) -> Dictionary:
	var cap := float(lim["smooth_max_dps"])
	if cap <= 0.0 or fps <= 0.0 or frames.size() < 2:
		return _skip("smooth_speed", "off" if cap <= 0.0 else "under 2 frames")
	var count := 0
	var worst := [0.0, "", 0]
	for s in frames.size() - 1:
		var hit := false
		for b in bones:
			var dps := _angle(frames, s, s + 1, b) * fps
			hit = hit or dps > cap
			if dps > float(worst[0]):
				worst = [dps, names[b], s + 1]
		count += 1 if hit else 0
	return _row("smooth_speed", count, int(lim["smooth_pops_allowed"]), "steps; fastest %s %.0f deg/s into frame %d" % [worst[1], worst[0], worst[2]], "%.0f deg/s" % cap)


# Missing: a bone the limits name that the rig lacks, a track bone the rig lacks, or a frame with fewer bones or a broken rotation.
# hot-script: rules quality tool, never in a match. Per-tick work here: WRITE IT IN RUST.
static func _bones(poses: Array, names: PackedStringArray, lim: Dictionary, untracked: PackedStringArray) -> Dictionary:
	var missing := PackedStringArray(untracked)
	for want: Variant in lim["bones"]:
		if not names.has(str(want)) and not missing.has(str(want)):
			missing.append(str(want))
	var broken := 0
	for pose: Array in poses:
		var bad := pose.size() < names.size()
		for q: Variant in pose:
			bad = bad or not (q is Quaternion) or not (q as Quaternion).is_finite() or not (q as Quaternion).is_normalized()
		broken += 1 if bad else 0
	var note := "missing: %s; broken frames %d" % [", ".join(missing) if not missing.is_empty() else "none", broken]
	return {"check": "smooth_bones", "pass": missing.is_empty() and broken == 0, "value": str(missing.size() + broken), "limit": "0", "note": note}

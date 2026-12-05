extends GSGameVisualQaCapture

## The avatar QA capture (docs/visual-qa.md, "Avatar, animation and view-model checks"): per avatar a turntable clip on its idle with
## the gs_game_avatar_check.gd rows, then each clip with the gs_game_anim_smoothness.gd rows. A preset extends this file by path and
## overrides the hooks below; the shot tool's sheets are the pose strip. Tool-only: no API level.

const AVATAR_CHECK := preload("res://addons/gs_game/qa/gs_game_avatar_check.gd")
const SMOOTHNESS := preload("res://addons/gs_game/qa/gs_game_anim_smoothness.gd")
const TURNTABLE := "turntable"

## Seconds of one turntable turn (0 = no turntable clip).
var turntable_seconds := 4.0
var pivot: Node3D = null
var avatar: Node3D = null


# Hooks a preset overrides

## The avatar ids.
func _avatars() -> PackedStringArray:
	return PackedStringArray()


## The animation clips of [param id] to check (names in its AnimationPlayer). Must not load the avatar (--list calls it).
func _avatar_clips(_id: String) -> PackedStringArray:
	return PackedStringArray()


## A fresh instance of avatar [param id], feet at its origin, facing -Z; null when it cannot be loaded.
func _spawn(_id: String) -> Node3D:
	return null


## What [param id] should look like: gs_game_avatar_check.gd DEFAULTS keys (height_m, parts, flat_ok ...).
func _expect(_id: String) -> Dictionary:
	return {}


## The player that drives [param id]'s clips; the default is the first AnimationPlayer under it.
func _player(_id: String) -> AnimationPlayer:
	if avatar == null:
		return null
	var found := avatar.find_children("*", "AnimationPlayer", true, false)
	return null if found.is_empty() else found[0] as AnimationPlayer


## The clip the turntable plays; the default is "idle" when the player has it, else none (the rest pose).
func _turntable_clip(id: String) -> String:
	var player := _player(id)
	return "idle" if player != null and player.has_animation("idle") else ""


# The base hooks

func _items() -> PackedStringArray:
	return _avatars()


func _clips(item: String) -> PackedStringArray:
	var out := PackedStringArray([TURNTABLE]) if turntable_seconds > 0.0 else PackedStringArray()
	out.append_array(_avatar_clips(item))
	return out


func _stage(item: String, clip: String) -> GSResult:
	if pivot != null:
		pivot.queue_free()
	pivot = Node3D.new()
	pivot.name = "AvatarQaPivot"
	root.add_child(pivot)
	avatar = _spawn(item)
	if avatar == null:
		return GSResult.fail(GSError.CODE_INVALID, "avatar %s did not spawn" % item)
	pivot.add_child(avatar)
	var player := _player(item)
	var anim := _turntable_clip(item) if clip == TURNTABLE else clip
	if anim != "":
		if player == null or not player.has_animation(anim):
			return GSResult.fail(GSError.CODE_INVALID, "avatar %s has no clip %s" % [item, anim])
		player.play(anim)
	return GSResult.success(avatar)


func _subject(_item: String) -> Node3D:
	return pivot


func _seconds(item: String, clip: String) -> float:
	if clip == TURNTABLE:
		return turntable_seconds
	var player := _player(item)
	return player.get_animation(clip).length if player != null and player.has_animation(clip) else 0.0


func _drive(item: String, clip: String, t: float, _frame: int) -> void:
	var player := _player(item)
	var anim := _turntable_clip(item) if clip == TURNTABLE else clip
	if player != null and anim != "" and player.has_animation(anim):
		var length := player.get_animation(anim).length
		player.seek(fmod(t, length) if clip == TURNTABLE and length > 0.0 else t, true)
	if clip == TURNTABLE and avatar != null:
		avatar.rotation.y = TAU * t / turntable_seconds


# The turntable spins the avatar in place, so its feet slide on purpose: that row is skipped and the avatar rows join.
func _checks(item: String, clip: String, rows: Array[Dictionary]) -> Array[Dictionary]:
	if clip == TURNTABLE:
		for i in rows.size():
			if rows[i]["check"] == "foot_slide":
				rows[i] = {"check": "foot_slide", "pass": true, "skip": true, "value": "-", "limit": "-", "note": "turntable spins in place"}
		rows.append_array(AVATAR_CHECK.inspect(avatar, _expect(item)))
		return rows
	var skeleton := _skeleton(item)
	var player := _player(item)
	var names := PackedStringArray()
	if skeleton != null:
		for b in skeleton.get_bone_count():
			names.append(skeleton.get_bone_name(b))
	var anim := player.get_animation(clip) if player != null and player.has_animation(clip) else null
	var limits := clip_limits.duplicate()
	limits.merge({"loop": anim != null and anim.loop_mode != Animation.LOOP_NONE}, false)
	rows.append_array(SMOOTHNESS.evaluate(poses, names, fps, limits, SMOOTHNESS.track_bones(anim, skeleton)))
	return rows

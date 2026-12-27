class_name GSGameCrowdLod
extends RefCounted

## What each member of a non-humanoid crowd (zombies, critters) costs to draw by where it is from the camera: how often its clip advances, whether it casts a shadow and how far it is drawn. One per world view, shared by its member views; [method refresh] once a frame.
## Humanoids get the same from GSHumanoidFigure. `cl_crowd_lod` 0 turns it off (every clip every frame, shadows always, no draw limit); a settings key (default `crowd_detail`) picks a preset: 0 low, 1 normal, 2 high.

const CHANNEL := "gs.game.crowd_lod"
const CVAR := "cl_crowd_lod"
const _Vis := preload("res://addons/gs_game/runtime/gs_game_client_vis.gd")

## Low, normal, high: [near, far, shadow_until, draw_until, offscreen_every].
const PRESETS := [
	[12.0, 25.0, 15.0, 70.0, 8],
	[22.0, 45.0, 30.0, 120.0, 8],
	[40.0, 80.0, 60.0, 160.0, 4],
]

## The tiers of a [method classify] code (low three bits), and the bit set past the shadow range.
const TIER_FAR := 3
const TIER_FARTHEST := 4
const TIER_OFF := 5
const TIER_MASK := 7
const BEYOND_SHADOW := 8

## `cl_crowd_lod`, shared by every crowd: false is the old full-cost path.
static var enabled := true

## Metres past which the clip is advanced every second frame, and every fourth.
var near := 22.0
var far := 45.0
## Metres past which it casts no shadow, and past which it is not drawn.
var shadow_until := 30.0
var draw_until := 120.0
## Frames between advances of a member outside the view (its pose is not seen, only a shadow).
var offscreen_every := 8
var detail := 1
## The settings key [method follow] reads.
var detail_key := &"crowd_detail"

var camera_at := Vector3.INF
var _planes: Array[Plane] = []
## The shared judge (`GSSimPresentLod`, gs-sim).
var _native: RefCounted = ClassDB.instantiate(&"GSSimPresentLod")
var _forward := Vector3.FORWARD
var _settings := PackedFloat64Array()


func _init() -> void:
	_settings.resize(10)


## Picks preset [param level] (0 low, 1 normal, 2 high).
func apply_detail(level: int) -> void:
	detail = clampi(level, 0, PRESETS.size() - 1)
	var p: Array = PRESETS[detail]
	near = p[0]
	far = p[1]
	shadow_until = p[2]
	draw_until = p[3]
	offscreen_every = p[4]
	GSLog.debug(CHANNEL, "crowd detail", {"level": detail})


## Follows [member detail_key] in [param store] (a settings store with get_int and changed) now and on change.
func follow(store: Object) -> void:
	if store == null:
		return
	apply_detail(store.call(&"get_int", detail_key, 1))
	var changed: Signal = store.get(&"changed")
	if not changed.is_connected(_on_changed):
		changed.connect(_on_changed.bind(store))


func _on_changed(key: StringName, _value: Variant, _why: StringName, store: Object) -> void:
	if key == detail_key:
		apply_detail(store.call(&"get_int", detail_key, 1))


## Where the camera is and what it sees this frame. Null (or `cl_crowd_lod 0`) keeps every member in view.
func refresh(camera: Camera3D) -> void:
	if not enabled or camera == null or not camera.is_inside_tree():
		camera_at = Vector3.INF
		_planes.clear()
		return
	camera_at = camera.global_position
	_planes.assign(camera.get_frustum())
	_forward = -camera.global_transform.basis.z


## How far a member is drawn ([member GeometryInstance3D.visibility_range_end]); 0 (no limit) with `cl_crowd_lod 0`.
func draw_range() -> float:
	return draw_until if enabled else 0.0


## Whether there is a camera to judge from (see [method refresh]). Without one every code is 0: every frame, with a shadow.
func judges() -> bool:
	return camera_at != Vector3.INF and not _planes.is_empty()


## The ten settings `GSSimPresentLod.classify` takes, from the ranges above; a whole-crowd batch passes the same.
func settings() -> PackedFloat64Array:
	# near2 below zero so every body is frustum-tested; the anim tiers are pushed out of reach.
	_settings[0] = -1.0
	_settings[1] = 0.0
	_settings[2] = 1.5
	_settings[3] = far * far
	_settings[4] = near * near
	_settings[5] = 1.0e30
	_settings[6] = 1.0e30
	_settings[7] = shadow_until * shadow_until
	_settings[8] = 1.0
	_settings[9] = 0.0
	return _settings


## One code per position of [param ats] in one native call: the tier ([constant TIER_OFF] unseen, else the clip rate
## by distance) and [constant BEYOND_SHADOW]. All zero when nothing judges ([method judges]).
func classify(ats: PackedVector3Array) -> PackedInt32Array:
	if not judges():
		var all := PackedInt32Array()
		all.resize(ats.size())
		return all
	return _native.call(&"classify", ats, camera_at, _forward, _planes, settings())


## Frames between clip advances for a member whose [method classify] code is [param code].
func every_coded(code: int) -> int:
	match code & TIER_MASK:
		TIER_OFF:
			return offscreen_every
		TIER_FARTHEST:
			return 4
		TIER_FAR:
			return 2
	return 1


## Whether a member with [param code] is near enough to cast a shadow.
func shadowed_coded(code: int) -> bool:
	return code & BEYOND_SHADOW == 0


func describe() -> Dictionary:
	return {"enabled": enabled, "detail": detail, "near": near, "far": far, "shadow_until": shadow_until,
		"draw_until": draw_until, "offscreen_every": offscreen_every}


## Adds `cl_crowd_lod` to [param c]'s console and reads `--cl_crowd_lod=0` from the user arguments.
static func add_console_var(c: Node) -> void:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % CVAR):
			enabled = a.get_slice("=", 1) not in ["0", "false", "off"]
	var local: Object = _Vis.local_source(c, StringName(CVAR))
	if local == null:
		return
	local.call(&"add_var", CVAR, "Crowd LOD (far/unseen clips advanced less, no far shadows, draw limit): 1 (default) or 0",
		func() -> Variant: return 1 if enabled else 0,
		func(v: Variant) -> Variant:
			enabled = str(v) not in ["0", "false", "off"]
			return GSResult.success(1 if enabled else 0))

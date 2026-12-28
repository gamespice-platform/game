class_name GSGameHitFlinch
extends RefCounted

## What being hit does to a first-person view: a roll and shake of the camera and a wobble of the aim while sighted, instead of dropping the sights.
## GameSpice Player Controller's GSFpsAimBreak and its sv_hit_* tunables are loaded by path; without them every call is a no-op.
## Wire it with [method GSGameClient.add_hit_flinch], then call [method GSGameClient.note_hit] where the game learns the local player was hurt.

const AIM_BREAK_SCRIPT := "res://addons/gs_player_controller/fp/core/gs_fps_aim_break.gd"

## Returns the active GSFpsSampler (duck-typed), or null.
var sampler_fn: Callable = Callable()
## Returns the view's Camera3D, or null.
var camera_fn: Callable = Callable()
## Returns true while the player holds the sights up. Unset means the wobble never applies.
var aim_fn: Callable = Callable()
## Returns the GSFpsTunables carrying the sv_hit_* values; unset uses the sampler's.
var tunables_fn: Callable = Callable()

var _aim_break: RefCounted = null
var _sim: Object = ClassDB.instantiate(&"GSSimHitFlinch") if ClassDB.class_exists(&"GSSimHitFlinch") else null


func _init() -> void:
	if ResourceLoader.exists(AIM_BREAK_SCRIPT):
		var script: Variant = load(AIM_BREAK_SCRIPT)
		if script is GDScript:
			_aim_break = (script as GDScript).new() as RefCounted


## Whether GameSpice Player Controller's flinch is present.
func available() -> bool:
	return _aim_break != null


## Records a hit of [param amount] damage on the local player; [param weapon_scale] is the held weapon's multiplier on the flinch.
func note_hit(amount: float = 0.0, weapon_scale: float = 1.0) -> void:
	if _aim_break == null:
		return
	var tunables: Variant = _tunables()
	if tunables != null:
		_aim_break.call(&"note_hit", _now(), tunables, amount, weapon_scale)


## True while the sights are refused (sv_unscope_hit), for a game that gates its aim on it.
func blocked() -> bool:
	return _aim_break != null and bool(_aim_break.call(&"blocked", _now()))


## Forgets any hit (respawn).
func clear() -> void:
	if _aim_break != null:
		_aim_break.call(&"clear")
	if _sim != null:
		_sim.call(&"forget")  # perf-lint: allow dynamic_call a native class reached by name


## Applies this frame's shake and wobble; the client calls it every frame. The game's hooks are asked here, the frame's work is native.
func drive() -> void:
	if _aim_break == null or _sim == null:
		return
	var sampler: Variant = sampler_fn.call() if sampler_fn.is_valid() else null
	var camera: Variant = camera_fn.call() if camera_fn.is_valid() else null
	var aiming: bool = aim_fn.is_valid() and bool(aim_fn.call())
	_sim.call(&"drive", _aim_break, _now(), sampler, camera, aiming)  # perf-lint: allow dynamic_call a native class reached by name


func _tunables() -> Variant:
	if tunables_fn.is_valid():
		return tunables_fn.call()
	var sampler: Variant = sampler_fn.call() if sampler_fn.is_valid() else null
	return (sampler as Object).get(&"tunables") if sampler is Object else null


static func _now() -> float:
	return Time.get_ticks_msec() * 0.001

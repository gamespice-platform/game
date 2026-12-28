class_name GSGameNpcLod
extends RefCounted

## The NPC half of a server's cost as cvars, from one call: perception on worker threads (`sv_threads_npc`)
## and the level-of-detail dials of GameSpice NPC AI and GameSpice NPC. All off until an operator turns them; names
## neither addon, so without them it parses and attaching is a no-op.

const CHANNEL := "game.npc_lod"
const SCHEDULER_SCRIPT := "res://addons/gs_npc_ai/runtime/gs_npc_ai_scheduler.gd"
const CONFIG_SCRIPT := "res://addons/gs_npc_ai/core/gs_npc_ai_scheduler_config.gd"

## cvar -> [default, min, max, scheduler config field ("" = not one), help]
const CVARS := {
	"npc_lod": [0, 0, 1, "enabled", "Think less often for NPCs far from every player (gs-npc-ai's scheduler). 0 thinks every tick."],
	"npc_lod_full": [30.0, 0, 10000, "full_range", "Metres: an NPC this close to a player thinks every tick."],
	"npc_lod_mid": [60.0, 0, 10000, "mid_range", "Metres: within this an NPC thinks every npc_lod_interval1 ticks."],
	"npc_lod_far": [120.0, 0, 10000, "far_range", "Metres: within this every npc_lod_interval2 ticks; beyond it every npc_lod_interval3."],
	"npc_lod_interval1": [3, 1, 1000, "tier1_interval", "Ticks between thinks at the middle tier."],
	"npc_lod_interval2": [10, 1, 1000, "tier2_interval", "Ticks between thinks at the far tier."],
	"npc_lod_interval3": [30, 0, 10000, "tier3_interval", "Ticks between thinks beyond npc_lod_far; 0 never."],
	"npc_lod_engaged": [1, 0, 3, "engaged_max_tier", "An NPC with a target is never calmer than this tier (0 = every tick)."],
	"npc_lod_budget_ms": [100.0, 0.1, 100, "budget_ms", "Most milliseconds all NPC thinks may take in a tick; 100 is no limit."],
	"npc_sense_quiet": [1, 1, 16, "", "An NPC that found nobody in reach senses this many times less often (1 = off)."],
}

## Profile types, for the workbench set.
const TYPES := {
	"npc_lod": "bool", "npc_lod_full": "float", "npc_lod_mid": "float", "npc_lod_far": "float",
	"npc_lod_interval1": "int", "npc_lod_interval2": "int", "npc_lod_interval3": "int",
	"npc_lod_engaged": "int", "npc_lod_budget_ms": "float", "npc_sense_quiet": "int",
}

var spawner: Object = null
var scheduler: Node = null
var console: GSConsole = null
var server_config: Object = null

var _host: Node = null
var _players: Callable = Callable()
var _applied := {}
## Set when a cvar changes (and at the start): the dials are written then, never walked per tick.
var _dirty := true
var _watched := false
var _lod_on := false


## Registers the cvars on [param console] (once).
static func ensure_cvars(p_console: GSConsole) -> void:
	for name: String in CVARS:
		if p_console.find_cvar(name) != null:
			continue
		var spec: Array = CVARS[name]
		var cv := p_console.cvar(name, str(spec[0]), String(spec[4]), GSConVar.FLAG_ARCHIVE)
		cv.with_range(float(spec[1]), float(spec[2]))


## Wires [param p_spawner] (a GSNpcSpawner, duck-typed) to the cvars. The scheduler is built the first time
## `npc_lod` is 1, so a server that never turns it on pays nothing. [param p_players] returns the positions the
## tiers measure from; null takes the spawner's candidates.
static func attach(p_host: Node, p_console: GSConsole, p_spawner: Object, p_server_config: Object = null,
		p_players: Callable = Callable()) -> GSGameNpcLod:
	if p_spawner == null or p_console == null:
		return null
	ensure_cvars(p_console)
	var lod := GSGameNpcLod.new()
	lod._host = p_host
	lod.console = p_console
	lod.spawner = p_spawner
	lod.server_config = p_server_config
	lod._players = p_players
	GSLog.debug(CHANNEL, "attached")
	lod.follow()
	return lod


## Advances the scheduler by [param delta] and, after a cvar changed, writes the dials; call once per server tick, before the NPCs are ticked (the scheduler's own frame hook would run at the engine's rate, not the server's).
func follow(delta: float = 0.0) -> void:
	if spawner == null or not is_instance_valid(spawner):
		return
	if server_config != null and server_config.has_method(&"npc_workers"):
		spawner.set(&"path_workers", int(server_config.call(&"npc_workers")))
	if _dirty:
		_apply()
	if delta > 0.0 and scheduler != null and _lod_on:
		scheduler.call(&"advance", delta)


func _apply() -> void:
	if not _watched:
		_watched = true
		for name: String in CVARS:
			var cv := console.find_cvar(name)
			if cv != null:
				cv.changed.connect(_on_cvar_changed)
	_dirty = false
	var limits: Object = spawner.get(&"limits")
	if limits != null:
		limits.set(&"sense_quiet_mult", console.get_int("npc_sense_quiet", 1))
	_lod_on = console.get_int("npc_lod", 0) != 0
	if scheduler == null:
		if not _lod_on or not _build_scheduler():
			return
	var cfg: Object = scheduler.get(&"config")
	for name: String in CVARS:
		var field := String(CVARS[name][3])
		if field.is_empty():
			continue
		var value: Variant = console.get_float(name, 0.0)
		value = value != 0.0 if TYPES[name] == "bool" else (int(value) if TYPES[name] == "int" else value)
		if _applied.get(name) != value:
			_applied[name] = value
			cfg.set(field, value)


func _on_cvar_changed(_old: String, _new: String) -> void:
	_dirty = true


## Drops the scheduler this built (the spawner it served is gone).
func release() -> void:
	if scheduler != null and is_instance_valid(scheduler):
		scheduler.queue_free()
	scheduler = null
	_applied.clear()
	_dirty = true


## One line per tier for the status page: thinks asked and granted.
func describe() -> Dictionary:
	if scheduler == null or not scheduler.has_method(&"describe"):
		return {"enabled": false}
	return scheduler.call(&"describe")


func _build_scheduler() -> bool:
	if not ResourceLoader.exists(SCHEDULER_SCRIPT) or not ResourceLoader.exists(CONFIG_SCRIPT) or _host == null:
		return false
	var made: Node = (load(SCHEDULER_SCRIPT) as GDScript).new()
	made.name = "NpcLod"
	made.set(&"auto_advance", false)
	made.call(&"apply_config", (load(CONFIG_SCRIPT) as GDScript).new())
	made.set(&"players_source", _players if _players.is_valid() else Callable(self, "_spawner_positions"))
	_host.add_child(made)
	made.call(&"register_service")
	scheduler = made
	return true


func _spawner_positions() -> Array:
	return spawner.call(&"candidate_positions") if spawner != null and spawner.has_method(&"candidate_positions") else []

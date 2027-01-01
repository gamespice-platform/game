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
var _dials: RefCounted = GSNativeHooks.make(&"GSSimNpcLodDials", "NPC cvars are not applied")
var _lod_on := false


## Registers the cvars on [param console] (once).
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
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
static func attach(p_host: Node, p_console: GSConsole, p_spawner: Object, p_server_config: Object = null,  # hot-script: rules runs once at load or setup: setup. Per-tick work here: WRITE IT IN RUST.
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
# native-twin: GSSimNpcLodDials.follow
# hot-script: hook asked by gs-sim only where a game overrides it. Per-tick work here: WRITE IT IN RUST.
func follow(delta: float = 0.0) -> void:
	if _dials != null:
		_dials.follow(self, delta)


# native-twin: GSSimNpcLodDials.apply
func _apply() -> void:
	if _dials != null:
		_dials.apply(self, CVARS, TYPES)


func _on_cvar_changed(_old: String, _new: String) -> void:
	_dirty = true


## Drops the scheduler this built (the spawner it served is gone).
# native-twin: GSSimNpcLodDials.release
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func release() -> void:
	if _dials != null:
		_dials.release(self)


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

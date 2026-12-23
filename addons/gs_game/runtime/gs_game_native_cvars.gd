class_name GSGameNativeCvars
extends RefCounted

## The runtime switches back to the script path for the addons' GameSpice Sim (gs-sim) fast paths. Each defaults on in its addon, except [code]objective_native[/code]; each cvar here sets that addon's static, so an operator can fall back without a rebuild, with the same result to the bit either way.
## [GSGameModule] binds them on load; a game on its own module calls [method register] with its [code]add_cvar[/code]. Each addon is looked up by path, so a game without it gets only the cvars it has, and an addon older than its switch gets none.

const CHANNEL := "game.native"

## [code][cvar, script path, static name, help][/code] per switch.
const SWITCHES: Array[Array] = [
	["bot_native", "res://addons/gs_bot/runtime/gs_bot_world.gd", "native_enabled",
		"1: the bots' sight scan runs in gs-sim when its library is installed (same result, cheaper); 0: in script. Without the library it is script either way"],
	["bot_native_pickup", "res://addons/gs_bot/runtime/gs_bot_brain.gd", "native_pickup",
		"1: a quiet bot chooses which weapon on the floor to walk to in gs-sim, over the drops packed once per tick, when its library has the choice (the same drop to the bit); 0: in script, reading the drops every time"],
	["bot_native_drops", "res://addons/gs_bot/runtime/gs_bot_world.gd", "native_drops",
		"1: the drops the bots read are packed once per tick in gs-sim, each weapon looked up once, when its library has the pack (the same table to the bit); 0: in script, every weapon looked up per drop"],
	["bot_native_unstick", "res://addons/gs_bot/runtime/gs_bot_unstick.gd", "native_enabled",
		"1: a bot's stuck watch (re-plan, hop, crouch-hop, side-step, the stranded report) steps in gs-sim when its library has it (the same answer to the bit); 0: in script"],
	["bot_native_act", "res://addons/gs_bot/runtime/gs_bot_brain.gd", "native_act",
		"1: a roaming bot's steer (walk, hold, drift, look, glance, turn and legs) runs in gs-sim when its library has it (the same moves to the bit); 0: in script"],
	["motor_native", "res://addons/gs_player_controller/fp/motion/gs_fps_physics_body_native.gd", "native_enabled",
		"1: the players' movement collision queries (sweep, rest contact, overlap) run in gs-sim when its library is installed (bit-identical to the script, so web and native clients still agree; cheaper); 0: in script. Without the library it is script either way"],
	["motor_native_tick", "res://addons/gs_player_controller/fp/motion/gs_fps_motor_base.gd", "native_tick",
		"1: a plain ground or air tick's start and end (ground check, friction, acceleration, gravity, collide-and-slide) run in gs-sim as one call each when its library has the motor tick (bit-identical to the script); 0: in script. Needs motor_native; without the library it is script either way"],
	["motor_native_full", "res://addons/gs_player_controller/fp/motion/gs_fps_motor_base.gd", "native_full",
		"1: with motor_native_tick, the whole tick (jumps, slides, launches, dashes, wall runs and wall jumps too) runs in gs-sim as one call when its library has it (bit-identical to the script); 0: only the start and end"],
	["ragdoll_native", "res://addons/gs_player_char/nodes/gs_player_ragdoll.gd", "native_pose",
		"1: a skinned ragdoll's bones follow its parts in gs-sim when its library is installed (the same bone poses as the script, to the bit; cheaper); 0: in script. Client-side looks only; without the library it is script either way"],
	["net_pack_native", "res://addons/gs_player_controller/fp/net/gs_fps_net_sync.gd", "native_pack",
		"1: the server packs each player's replicated flags, timers and stamina in gs-sim when its library is installed (the same integers as the script, to the bit; cheaper); 0: in script. Without the library it is script either way"],
	["npc_native_nav", "res://addons/gs_npc/nav/gs_npc_nav_builder.gd", "native_nav",
		"1: an NPC navigation graph builds its points, edges and cover in gs-sim when its library is installed (the same graph to the bit); 0: in script. Takes effect at the next build; needs gs-npc API 8"],
	["npc_native_avoid", "res://addons/gs_npc_ai/runtime/gs_npc_ai_avoidance.gd", "native_avoid",
		"1: a gs-npc-ai avoidance node runs its separation pass in gs-sim when its library is installed (the same velocities to the bit); 0: in script. Needs gs-npc-ai API 6"],
	["npc_native_crowd", "res://addons/gs_npc_ai/steer/gs_npc_ai_crowd.gd", "native",
		"1: the NPCs' crowd separation and the steer brain's gather read one grid a tick in gs-sim (GSSimCrowdGrid) when its library is installed (the same push to the bit); 0: the script grid. Takes effect at the next refill; needs gs-npc-ai API 7"],
	["npc_native_count", "res://addons/gs_npc/runtime/gs_npc_proximity.gd", "native",
		"1: how many NPCs stand near each player (the director's threat count, GSNpcSpawner.count_near_each) is counted in gs-sim over one crowd grid (GSSimCrowdGrid.count_within) when its library is installed (the same counts to the bit); 0: in script. Needs gs-npc API 10"],
	["net_interp_tracks_only", "res://addons/gs_net/snapshot/gs_net_interpolator.gd", "native_tracks_only",
		"1: a client keeps the others' snapshot samples only in gs-sim's interpolator when its library is installed (the same draws to the bit; no GDScript tracks); 0: the GDScript tracks are kept beside it. Takes effect at the next connect; needs gs-net API 31"],
	["net_writer_native", "res://addons/gs_net/wire/gs_net_writer.gd", "native_pack",
		"1: a net writer's bit fields (inputs, commands, snapshots) are packed in one gs-sim call per flush when its library is installed (the same bytes to the bit; far fewer native calls); 0: one script write_bits per field. Takes effect for the next writer; needs gs-net API 32"],
	["props_native_panes", "res://addons/gs_props/runtime/gs_prop_pane_impacts.gd", "native_enabled",
		"1: fast props and players are swept against a map's glass in gs-sim when its library is installed (the same hits to the bit); 0: in script. Without the library it is script either way; needs gs-props API 9"],
	["figure_native_clips", "res://addons/gs_player_char/nodes/gs_humanoid_native_clips.gd", "native",
		"1: a humanoid figure plays its clips in gs-sim (GSSimClipPlayer) when its library is installed, its AnimationPlayer left inactive (the same pose to the bit; cheaper); 0: on the AnimationPlayer. Client-side looks only; takes effect for the next body built; without the library it is the AnimationPlayer either way"],
	["figure_native_strides", "res://addons/gs_player_char/nodes/gs_humanoid_native_clips.gd", "strides",
		"1: with figure_native_clips, a figure's stride-matched clip rate and advance are one gs-sim call a frame (GSSimClipPlayer.stride_step) when its library has it (the same pose, rate and stride fraction to the bit); 0: the stride tables are read in script. Without stride_step in the library it is script either way"],
	["objective_native", "res://addons/gs_objective/runtime/gs_objective_native.gd", "native_enabled",
		"1: a round's objectives (points, bombs, carts, flags, rescues, holdouts) tick in gs-sim when its library is installed (the same rules and signals); 0, the default: in script, which measured cheaper. A set with a script or a team gate of the game's own is script either way; needs gs-objective API 3"],
]


## Adds every switch whose addon is in this build through [param add] ([code]add_cvar(name, value, help, flags)[/code], as
## GSModule's), each defaulting to the addon's current value. A name in [param skip] is left to the caller. Returns the cvars made.
static func register(add: Callable, flags: int = GSConVar.FLAG_ARCHIVE, skip: PackedStringArray = PackedStringArray()) -> Array[GSConVar]:
	var made: Array[GSConVar] = []
	for row: Array in SWITCHES:
		if skip.has(String(row[0])):
			continue
		var cv := register_one(add, row, flags)
		if cv != null:
			made.append(cv)
	return made


## One [constant SWITCHES] row: null when its addon or static is missing, or [param add] made nothing.
static func register_one(add: Callable, row: Array, flags: int) -> GSConVar:
	var name := String(row[0])
	var script := script_at(String(row[1]))
	if script == null:
		return null
	var field := StringName(String(row[2]))
	var now: Variant = script.get(field)
	if not now is bool:
		return null
	var made: Variant = add.call(name, "1" if bool(now) else "0", String(row[3]), flags)
	if not made is GSConVar:
		GSLog.warn(CHANNEL, "native switch not bound", {"cvar": name})
		return null
	var cv := (made as GSConVar).with_range(0.0, 1.0)
	cv.changed.connect(func(_old: String, value: String) -> void: script.set(field, value.to_float() >= 0.5))
	return cv


## The script at [param path] when this build has it, else null.
static func script_at(path: String) -> Script:
	if not ResourceLoader.exists(path):
		return null
	return load(path) as Script

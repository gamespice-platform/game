class_name GSGameNativeCvars
extends RefCounted

## Cvars that set an addon's static switch. The table is empty: GameSpice Sim (gs-sim) is the only path for the addons' fast paths, so none keeps a script path to switch back to.
## [GSGameModule] binds them on load; a game on its own module calls [method register] with its [code]add_cvar[/code]. Each addon is looked up by path, so a game without it gets only the cvars it has, and an addon without the static gets none.

const CHANNEL := "game.native"

## [code][cvar, script path, static name, help][/code] per switch.
const SWITCHES: Array[Array] = []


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

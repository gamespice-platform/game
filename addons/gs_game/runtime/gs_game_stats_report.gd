class_name GSGameStatsReport
extends RefCounted

## The family's one switch for filing a server's stats with the backbone: the cvar `stats_report`.

const CHANNEL := "game.stats"
const CVAR := "stats_report"
const TIMER_NAME := "StatsReportTimer"
const ACHIEVEMENTS_SERVICE := &"gs_achievements"
const _HANDLER := &"gs_stats_report_handler"
const _DRAIN := preload("res://addons/gs_game/runtime/gs_game_stats_drain.gd")


## Registers `stats_report` (default 1; `stats_report 0` in a cfg opts out) on [param module], plus each name in [param legacy] as an alias that
## moves with it. [param apply] is func(on: bool) -> GSResult for a game that drives its own tracker;
## unset, [method apply_default] flips the tracker the module's feed or the registry holds.
static func bind(module: GSModule, apply: Callable = Callable(), legacy: PackedStringArray = PackedStringArray()) -> GSConVar:
	var flags := GSConVar.FLAG_ARCHIVE | GSConVar.FLAG_NOTIFY
	var existing: GSConVar = module.console.find_cvar(CVAR) if module.console != null else null
	var primary := existing if existing != null else module.add_cvar(CVAR,
		"1", "File player stats with the backbone (1) or keep them on this server (0); uses the server's own backbone ticket", flags
	).with_min(0.0).with_max(1.0)
	var all: Array[GSConVar] = [primary]
	for old_name: String in legacy:
		all.append(module.add_cvar(old_name, "1", "Alias of %s" % CVAR, flags).with_min(0.0).with_max(1.0))

	# Weak refs throughout: the cvar's own signal must not hold the cvar (or the module that owns it) alive.
	var refs: Array[WeakRef] = []
	for cv: GSConVar in all:
		refs.append(weakref(cv))
	var module_ref := weakref(module)
	var busy := [false]
	var run := func(on: bool) -> void:
		var m := module_ref.get_ref() as GSModule
		if m == null:
			return
		var res: GSResult = apply.call(on) if apply.is_valid() else apply_default(m, on)
		_apply_achievements(achievements_of(m, apply), on and res.ok)
		GSLog.info(CHANNEL, "stats reporting", {"on": on, "ok": res.ok})
	var follow := func(changed_cv: GSConVar, new_value: String) -> void:
		if busy[0]:
			return
		busy[0] = true
		var on := new_value.to_int() != 0
		for ref: WeakRef in refs:
			var other := ref.get_ref() as GSConVar
			if other != null and other != changed_cv:
				other.force_set("1" if on else "0")
		busy[0] = false
		run.call(on)
	for i in all.size():
		var idx := i
		var cv: GSConVar = all[i]
		# A second bind (a game's own after GSGameModule's) replaces the first, not stacks on it.
		if cv.has_meta(_HANDLER) and cv.changed.is_connected(cv.get_meta(_HANDLER)):
			cv.changed.disconnect(cv.get_meta(_HANDLER))
		var handler := func(_old: String, new_value: String) -> void:
			follow.call(refs[idx].get_ref() as GSConVar, new_value)
		cv.changed.connect(handler)
		cv.set_meta(_HANDLER, handler)

	# On unless a cfg set any of the names to 0.
	var on_at_boot := true
	for cv: GSConVar in all:
		on_at_boot = on_at_boot and cv.get_int() != 0
	follow.call(null, "1" if on_at_boot else "0")

	var primary_ref := refs[0]
	var reapply := func() -> void:
		var cv := primary_ref.get_ref() as GSConVar
		if cv != null and cv.get_int() != 0:
			run.call(true)
	var find := func() -> Array: return [
		tracker_of(module_ref.get_ref() as GSModule, apply), achievements_of(module_ref.get_ref() as GSModule, apply),
		boards_of(module_ref.get_ref() as GSModule, apply)]
	var _drain := _DRAIN.attach(module, module.server, reapply, find)
	return primary


## The stats tracker behind the switch: the `stats` of the progress object [param apply] belongs to, else the one [param module]'s feed
## holds, else the registered one. Null when there is none.
static func tracker_of(module: GSModule, apply: Callable = Callable()) -> Object:
	var tracker := _held_by(apply.get_object() if apply.is_valid() else null, &"stats")
	if tracker != null:
		return tracker
	if module is GSGameModule and (module as GSGameModule).stats_feed != null:
		tracker = (module as GSGameModule).stats_feed.active_tracker()
	return tracker if tracker != null else GSRegistry.get_service(GSGameStatsFeed.SERVICE)


## The achievement tracker beside that stats tracker (a game's progress node holds both as `stats` and `achievements`, and most do not
## register it), else the registered one. Null when there is none.
static func achievements_of(module: GSModule, apply: Callable = Callable()) -> Object:
	var stats := tracker_of(module, apply)
	var beside := _held_by((stats as Node).get_parent() if stats is Node else null, &"achievements")
	return beside if beside != null else GSRegistry.get_service(ACHIEVEMENTS_SERVICE)


## The leaderboard manager a game runs itself, as `boards` on its progress node, its module or the module's `game`. Null when there is none.
static func boards_of(module: GSModule, apply: Callable = Callable()) -> Object:
	var stats := tracker_of(module, apply)
	for holder: Object in [(stats as Node).get_parent() if stats is Node else null, module, _held_by(module, &"game")]:
		var held := _held_by(holder, &"boards")
		if held != null and "reporter" in held and "report_to_backbone" in held:
			return held
	return null


static func _held_by(holder: Object, field: StringName) -> Object:
	var held: Variant = holder.get(field) if holder != null and field in holder else null
	return held as Object if held is Object and is_instance_valid(held) else null


## Turns the backbone report on the module's tracker on or off. The reporter signs with the registered
## backbone client's own ticket, so nothing is configured here.
static func apply_default(module: GSModule, on: bool) -> GSResult:
	var tracker := tracker_of(module)
	if tracker == null or not tracker.has_method("flush") or tracker.get("reporter") == null:
		return GSResult.fail(GSError.CODE_STATE, "There is no stats tracker.")

	if not on:
		tracker.set("report_to_backbone", false)
		return GSResult.success(false)

	var reporter: Object = tracker.get("reporter")
	if not reporter.call("is_available"):
		tracker.set("report_to_backbone", false)
		# Reporting is on by default, so a server with no token is the ordinary case, not a fault.
		GSLog.info(CHANNEL, "stats reporting needs a backbone client with STATS_WRITE; staying off")
		return GSResult.fail(GSError.CODE_STATE, "No backbone client to report stats through.")

	tracker.set("report_to_backbone", true)
	tracker.set("define_on_start", true)
	var node := tracker as Node
	var interval := float(tracker.get("report_interval"))
	if node != null and interval > 0.0 and node.get_node_or_null(TIMER_NAME) == null:
		var timer := Timer.new()
		timer.name = TIMER_NAME
		timer.wait_time = interval
		timer.autostart = true
		timer.timeout.connect(func() -> void: tracker.call("flush"))
		node.add_child(timer)
	return GSResult.success(true)


## The achievement tracker follows the same switch, and only with a client to report through.
static func _apply_achievements(tracker: Object, on: bool) -> void:
	if tracker == null or not ("report_to_backbone" in tracker):
		return
	var reporter: Variant = tracker.get("reporter")
	tracker.set("report_to_backbone", on and reporter is Object and bool((reporter as Object).call("is_available")))

class_name GSGameCheckSuite
extends Node

## Base for a game's `examples/headless_*.gd` suite: pass/fail counting, `_check`, and a summary that also fails when fewer checks ran than expected.

var _passed := 0
var _failed := 0
var _failures := PackedStringArray()
var _broken := false

## Where the calling thread's on-CPU time is read (nanoseconds, first field); Linux with schedstats.
const CPU_SCHEDSTAT := "/proc/thread-self/schedstat"


## The calling thread's CPU time in microseconds, for a check that bounds what a tick COSTS. Wall time (Time.get_ticks_usec) also counts every moment the box ran something else, so a suite judging a 64 Hz budget failed on a loaded build box and passed alone.
## A thread's on-CPU time (/proc/thread-self/schedstat: ns precision, unlike utime/stime in /proc/self/stat at 10 ms) does not grow while the thread waits for a core; Godot's Performance.TIME_PROCESS is a frame time (wall), so it is no help. Off Linux, or where schedstats are off (reads 0), this returns wall time: still correct, just no better under load.
## [method cpu_is_real] says which a run got. Read it on the same thread twice and subtract; the absolute value means nothing.
static func cpu_usec() -> int:
	var ns := _schedstat_ns()
	return ns / 1000 if ns > 0 else Time.get_ticks_usec()


## True when [method cpu_usec] counts CPU time, false when it fell back to wall time.
static func cpu_is_real() -> bool:
	return _schedstat_ns() > 0


static func _schedstat_ns() -> int:
	if not FileAccess.file_exists(CPU_SCHEDSTAT):
		return 0
	var f := FileAccess.open(CPU_SCHEDSTAT, FileAccess.READ)
	if f == null:
		return 0
	var parts := f.get_line().split(" ")
	return int(parts[0]) if parts.size() >= 2 else 0


## Records one check; returns [param ok] so a caller can skip what depends on it.
func _check(ok: bool, what: String, detail := "") -> bool:
	if ok:
		_passed += 1
		print("  ok    %s" % what)
	else:
		_failed += 1
		_failures.append(_failure_prefix() + (what if detail == "" else "%s — %s" % [what, detail]))
		print("  FAIL  %s%s%s" % [_failure_prefix(), what, "" if detail == "" else " — " + detail])
	return ok


## Text put before a failed check's name (a subclass returns the course or map under test).
func _failure_prefix() -> String:
	return ""


## Prints the totals and failures, then quits: 1 on a failure or when [param expected] (if not -1) checks did not all run.
func _report(expected := -1) -> void:
	print("")
	print("%d passed, %d failed" % [_passed, _failed])
	for line in _failures:
		print("  FAIL  %s" % line)
	if expected >= 0 and _passed + _failed != expected:
		print("ERROR: %d checks ran, %d expected." % [_passed + _failed, expected])
		_broken = true
	get_tree().quit(1 if _failed > 0 or _broken else 0)


## [method _report] for a suite that counts sections: also fails unless [param entered] sections all finished and equal [param sections].
func _report_sections(entered: int, finished: int, sections: int, checks := -1) -> void:
	print("")
	print("%d sections entered, %d finished" % [entered, finished])
	if entered != finished or entered != sections:
		print("ERROR: %d of %d sections finished, %d expected." % [finished, entered, sections])
		_broken = true
	_report(checks)


## F9 on a game's [GSGameMapEditSpawns] [param model] (registered with [param wb] before it started): the key toggles edit mode and a saved override moves a spawn the game then reads. Four checks, three passed with a note where gs-workbench is not linked.
func _section_map_edit(wb: GSGameWorkbench, model: GSGameMapEditSpawns) -> void:
	if not GSGameMapEditMode.available() or wb.api == null or model == null:
		for note: String in ["the map editor is built", "F9 turns it on", "F9 turns it off", "an override moves a spawn"]:
			_check(true, "%s (no gs-workbench linked, skipped)" % note)
		return
	const ROOT := "user://spawn_edit_check"
	(wb.api.get("runtime") as Object).set("save_root", ROOT)
	model.spawn_set.roots = PackedStringArray([ROOT])
	var world := Node3D.new()
	add_child(world)
	var cam := Camera3D.new()
	world.add_child(cam)
	var mode := model.attach(self, wb, func() -> Camera3D: return cam, func() -> Node: return world)
	_check(mode != null, "the map editor is built over the workbench")
	if mode == null:
		_check(false, "F9 turns it on")
		_check(false, "F9 turns it off")
		_check(false, "an override moves a spawn")
		return
	var key := InputEventKey.new()
	key.keycode = KEY_F9
	key.physical_keycode = KEY_F9
	key.pressed = true
	mode.get_viewport().push_input(key)
	_check(mode.is_active(), "F9 turns edit mode on")
	var sites := model.sites()
	var id := String(sites[0].id) if not sites.is_empty() else ""
	var to: Vector3 = sites[0].position + Vector3(7.0, 0.0, 5.0) if not sites.is_empty() else Vector3.ZERO
	var moved: bool = not id.is_empty() and mode.editor.call(&"move_point", id, to)
	var after := model.sites()
	var found := false
	for s: GSSpawnSite in after:
		found = found or (String(s.id) == id and s.position.is_equal_approx(to))
	mode.get_viewport().push_input(key)
	_check(not mode.is_active(), "F9 turns it off")
	_check(moved and found, "an override moves a spawn", id)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(ROOT))
	world.queue_free()


## The pause menu's Server page (GameSpice Menu 29) finds the open workbench by its group and offers its buttons; three checks, passed with a note where the menu is not linked.
func _section_server_page(wb: GSGameWorkbench) -> void:
	const PATH := "res://addons/gs_menu/stock/gs_menu_server.gd"
	if not ResourceLoader.exists(PATH):
		for note: String in ["the workbench is usable", "the menu finds it", "its Server button shows"]:
			_check(true, "%s (no gs-menu linked, skipped)" % note)
		return
	var server: GDScript = load(PATH)
	_check(wb.usable() and wb.is_in_group(&"gs_workbench"), "the workbench is usable and in the gs_workbench group")
	_check(server.call(&"workbench_of", self) == wb, "the pause menu's Server page finds it")
	var menu: Node = (load("res://addons/gs_menu/runtime/gs_menu.gd") as GDScript).new()
	menu.set(&"manage_pointer", false)
	add_child(menu)
	menu.call(&"setup")
	var row: Variant = menu.call(&"find_row", &"server_workbench")
	_check(row != null and row.call(&"is_shown", null) and menu.call(&"page", &"server").call(&"is_shown"), "the Server page shows a Workbench button")
	menu.free()

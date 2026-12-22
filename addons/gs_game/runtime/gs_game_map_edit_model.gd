extends RefCounted

## The map editor's state without its window: which provider's tab is open, the filtered object list, the selection, the snap, the armed palette brush, and every action on the selection as one undo step. The shell (gs_game_map_edit_shell.gd) draws it and feeds it; a suite can drive it alone.

const Provider := preload("gs_game_map_edit_provider.gd")

## The list, a value, the history or the unsaved mark changed.
signal changed
signal selection_changed
signal tab_changed
## The palette brush or the snap changed.
signal tool_changed
signal status(text: String)
## The player picked an offered tab whose objects are not loaded yet.
signal tab_wanted(tab_id: String)

var providers: Array[Provider] = []
## Tabs that can be opened but are not loaded: [{id, title}].
var offers: Array[Dictionary] = []
var active: Provider = null
## Selected ids; the last one is the primary (the handles and the inspector follow it).
var selection: PackedStringArray = []
var search := ""
var kind_filter := ""
var team_filter := ""
var snap_on := true
var grid := 0.25
var angle := 15.0
## A 2D game's plane: positions snap in x and y, and there is no ground to keep.
var flat := false
## The palette entry a click in the world places; "" selects instead.
var brush := ""

var _rows: Array[Dictionary] = []
var _by_id: Dictionary[String, Dictionary] = {}
# provider id -> Array of [undo count before, after] of the actions that took more than one step.
var _groups: Dictionary[String, Array] = {}
var _undone: Dictionary[String, Array] = {}
var _running := false


# --- tabs ---

func add(provider: Provider, context: Dictionary) -> void:
	providers.append(provider)
	for i in range(offers.size() - 1, -1, -1):
		if str(offers[i]["id"]) == provider.id():
			offers.remove_at(i)
	provider.attach(context)
	provider.changed.connect(_on_provider_changed.bind(provider))
	provider.status.connect(_on_provider_status.bind(provider))
	provider.selection_wanted.connect(_on_selection_wanted.bind(provider))
	provider.set_shown(false)
	tab_changed.emit()


func drop(provider: Provider) -> void:
	if not provider in providers:
		return
	provider.changed.disconnect(_on_provider_changed)
	provider.status.disconnect(_on_provider_status)
	provider.selection_wanted.disconnect(_on_selection_wanted)
	if active == provider:
		active = null
		selection = []
		_reload()
	provider.detach()
	providers.erase(provider)
	_groups.erase(provider.id())
	_undone.erase(provider.id())
	tab_changed.emit()


func find(tab_id: String) -> Provider:
	for p in providers:
		if p.id() == tab_id:
			return p
	return null


## Opens a tab; one that is only offered is asked for with [signal tab_wanted].
func open_tab(tab_id: String) -> bool:
	var next := find(tab_id)
	if next == null:
		tab_wanted.emit(tab_id)
		return false
	if next == active:
		return true
	if active != null:
		active.selection_changed(PackedStringArray())
		active.set_shown(false)
	active = next
	selection = []
	brush = ""
	kind_filter = ""
	team_filter = ""
	next.set_shown(true)
	_reload()
	tab_changed.emit()
	selection_changed.emit()
	return true


func any_dirty() -> bool:
	for p in providers:
		if p.dirty():
			return true
	return false


# --- the list ---

## The rows that pass the search and both filters.
func rows() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var words := search.to_lower().split(" ", false)
	for row in _rows:
		if kind_filter != "" and str(row.get("kind", "")) != kind_filter:
			continue
		if team_filter != "" and str(row.get("team", "")) != team_filter:
			continue
		var text := ("%s %s %s" % [row.get("name", ""), row.get("kind", ""), row.get("team", "")]).to_lower()
		var hit := true
		for word in words:
			hit = hit and text.contains(word)
		if hit:
			out.append(row)
	return out


func total() -> int:
	return _rows.size()


func row(object_id: String) -> Dictionary:
	return _by_id.get(object_id, {})


func label_of(object_id: String) -> String:
	return str(row(object_id).get("name", object_id))


## What a box being drawn with the brush says: its kind and its size on the ground.
func box_label(box: AABB) -> String:
	return "%s %.1f x %.1f m" % [brush, box.size.x, box.size.z]


## The values of [param field] ("kind", "team") the objects have, for a filter.
func values_of(field: String) -> PackedStringArray:
	var out := PackedStringArray()
	for r in _rows:
		var v := str(r.get(field, ""))
		if v != "" and not out.has(v):
			out.append(v)
	out.sort()
	return out


func _reload() -> void:
	_rows = active.rows() if active != null else ([] as Array[Dictionary])
	_by_id.clear()
	for r in _rows:
		_by_id[str(r["id"])] = r
	var kept := PackedStringArray()
	for object_id in selection:
		if _by_id.has(object_id):
			kept.append(object_id)
	if kept.size() != selection.size():
		selection = kept
		if active != null:
			active.selection_changed(selection)
		selection_changed.emit()
	changed.emit()


func _on_provider_changed(provider: Provider) -> void:
	if provider == active and not _running:
		_reload()


func _on_provider_status(text: String, provider: Provider) -> void:
	if provider == active:
		status.emit(text)


func _on_selection_wanted(ids: PackedStringArray, provider: Provider) -> void:
	if provider == active:
		_reload()
		select(ids)


# --- selection ---

func primary() -> String:
	return selection[selection.size() - 1] if not selection.is_empty() else ""


func select(ids: PackedStringArray) -> void:
	var next := PackedStringArray()
	for object_id in ids:
		if _by_id.has(object_id) and not next.has(object_id):
			next.append(object_id)
	if next == selection or active == null:
		return
	selection = next
	active.selection_changed(selection)
	selection_changed.emit()


## Adds the object to the selection, or takes it out.
func toggle(object_id: String) -> void:
	var next := selection.duplicate()
	var at := next.find(object_id)
	if at >= 0:
		next.remove_at(at)
	else:
		next.append(object_id)
	select(next)


func select_all() -> void:
	var ids := PackedStringArray()
	for r in rows():
		ids.append(str(r["id"]))
	select(ids)


## The object a ray hits first, "" for none; [param after] picks the next one behind it, so repeated clicks go through a stack. Objects the list filters out cannot be hit.
func pick(from: Vector3, dir: Vector3, after: String = "") -> String:
	var hits: Array[Dictionary] = []
	if active == null:
		return ""
	for r in rows():
		var object_id := str(r["id"])
		var spot := active.placement(object_id)
		if spot.is_empty():
			continue
		var box := active.outline(object_id)
		var turned := Basis(Vector3.UP, deg_to_rad(float(spot.get("yaw", 0.0))))
		var at: Vector3 = spot["pos"]
		var local_from := (from - at) * turned
		var local_dir := dir * turned
		# Standing inside a zone, a click means what is in front, so the box around the eye comes last.
		if box.has_point(local_from):
			hits.append({"id": object_id, "far": 100000.0 + box.size.length()})
			continue
		var hit: Variant = box.intersects_ray(local_from, local_dir)
		if hit is Vector3:
			hits.append({"id": object_id, "far": local_from.distance_to(hit as Vector3)})
	if hits.is_empty():
		return ""
	hits.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["far"]) < float(b["far"]))
	for i in hits.size():
		if str(hits[i]["id"]) == after:
			return str(hits[(i + 1) % hits.size()]["id"])
	return str(hits[0]["id"])


# --- actions: each is one undo step ---

## Runs [param action] (Callable() -> bool) on the active provider and makes everything it stored undo together.
func run(action: Callable) -> bool:
	if active == null or _running:
		return false
	var provider := active
	var before := provider.undo_count()
	_running = true
	var ok := bool(action.call())
	_running = false
	var after := provider.undo_count()
	if after != before:
		_undone.erase(provider.id())
		var groups := _groups_of(_groups, provider)
		if after < before:
			groups.clear()
		while not groups.is_empty() and int(groups[groups.size() - 1][1]) > before:
			groups.pop_back()
		if after > before + 1:
			groups.append([before, after])
	_reload()
	return ok


func _groups_of(store: Dictionary[String, Array], provider: Provider) -> Array:
	if not store.has(provider.id()):
		store[provider.id()] = []
	return store[provider.id()]


func undo() -> bool:
	return _step(_groups, _undone, true)


func redo() -> bool:
	return _step(_undone, _groups, false)


func _step(from: Dictionary[String, Array], to: Dictionary[String, Array], back: bool) -> bool:
	if active == null or (active.undo_count() if back else active.redo_count()) == 0:
		status.emit("nothing to %s" % ("undo" if back else "redo"))
		return false
	var groups := _groups_of(from, active)
	var here := active.undo_count()
	var goal := here - 1 if back else here + 1
	if not groups.is_empty() and int(groups[groups.size() - 1][1 if back else 0]) == here:
		var group: Array = groups.pop_back()
		_groups_of(to, active).append(group)
		goal = int(group[0 if back else 1])
	_running = true
	var ok := true
	while ok and active.undo_count() != goal:
		ok = active.undo() if back else active.redo()
	_running = false
	_reload()
	status.emit("undone" if back else "redone")
	return ok


func snapped_pos(at: Vector3) -> Vector3:
	return at.snapped(Vector3.ONE * grid) if snap_on and grid > 0.0 else at


## A point on a surface: snapped along the ground only, so the object stays on the floor it was put on.
func snapped_on_ground(at: Vector3) -> Vector3:
	var to := snapped_pos(at)
	return to if flat else Vector3(to.x, at.y, to.z)


## Places the armed brush and selects what it made.
func create(at: Vector3, facing: Vector3) -> String:
	if active == null or brush.is_empty():
		return ""
	var made: Array[String] = [""]
	run(func() -> bool:
		made[0] = active.create(brush, snapped_on_ground(at), facing)
		return made[0] != "")
	if made[0] != "":
		select(PackedStringArray([made[0]]))
	else:
		status.emit("%s could not be placed here" % brush)
	return made[0]


## Places the armed brush as a box between two corners on the ground, in one undo step.
func create_area(a: Vector3, b: Vector3) -> String:
	if active == null or brush.is_empty():
		return ""
	var box := area_box(a, b)
	var made: Array[String] = [""]
	run(func() -> bool:
		made[0] = active.create(brush, box.position, Vector3.FORWARD)
		if made[0] != "":
			active.place(made[0], {"pos": box.position, "size": box.size})
		return made[0] != "")
	if made[0] != "":
		select(PackedStringArray([made[0]]))
	else:
		status.emit("%s could not be placed here" % brush)
	return made[0]


## The box two corners make: `position` is the middle of its base (as [method GSGameMapEditProvider.placement] has it), `size` its extent.
func area_box(a: Vector3, b: Vector3) -> AABB:
	var from := snapped_on_ground(a)
	var to := snapped_on_ground(b)
	var low := from.min(to)
	var high := from.max(to)
	var tall := 3.0
	if active != null and active.has_method(&"area_height"):
		tall = float(active.call(&"area_height", brush))
	var size := Vector3(maxf(high.x - low.x, 0.5), maxf(high.y - low.y, tall), maxf(high.z - low.z, 0.5))
	return AABB(Vector3((low.x + high.x) * 0.5, low.y, (low.z + high.z) * 0.5), size)


## Moves the whole selection by [param delta].
func move_by(delta: Vector3) -> bool:
	return _each(func(object_id: String, spot: Dictionary) -> bool:
		return active.place(object_id, {"pos": (spot["pos"] as Vector3) + delta}))


## Moves the selection so its primary object stands at [param at].
func move_to(at: Vector3) -> bool:
	var spot := active.placement(primary()) if active != null else {}
	return not spot.is_empty() and move_by(at - (spot["pos"] as Vector3))


## Turns the selection about the primary object; one that cannot turn only moves around it.
func turn_by(degrees: float) -> bool:
	if active == null or selection.is_empty():
		return false
	var pivot: Vector3 = active.placement(primary()).get("pos", Vector3.ZERO)
	var by := Basis(Vector3.UP, deg_to_rad(degrees))
	return _each(func(object_id: String, spot: Dictionary) -> bool:
		var to := {}
		if bool(spot.get("turns", false)):
			to["yaw"] = fposmod(float(spot["yaw"]) + degrees, 360.0)
		if object_id != primary():
			to["pos"] = pivot + by * ((spot["pos"] as Vector3) - pivot)
		return to.is_empty() or active.place(object_id, to))


## Sets some of `pos`, `yaw` and `size` of one object (the end of a handle drag, a typed number).
func place(object_id: String, to: Dictionary) -> bool:
	return run(func() -> bool: return active.place(object_id, to))


func set_property(key: String, value: Variant) -> bool:
	return _each(func(object_id: String, _spot: Dictionary) -> bool:
		return active.set_property(object_id, key, value))


func remove_selected() -> bool:
	var count := selection.size()
	var ok := _each(func(object_id: String, _spot: Dictionary) -> bool: return active.remove(object_id))
	if ok:
		status.emit("deleted %d" % count)
	return ok


## Copies the selection beside itself, and selects the copies.
func duplicate_selected() -> bool:
	var made := PackedStringArray()
	var by := Vector3(maxf(grid, 1.0), 0.0, 0.0)
	# The array is shared with the lambda through a one-element holder: a packed array is captured by value.
	var holder: Array[PackedStringArray] = [made]
	var ok := _each(func(object_id: String, spot: Dictionary) -> bool:
		var copy := active.duplicate_object(object_id, (spot["pos"] as Vector3) + by)
		if copy.is_empty():
			return false
		holder[0].append(copy)
		return true)
	if not holder[0].is_empty():
		select(holder[0])
		status.emit("duplicated %d" % holder[0].size())
	return ok


func _each(action: Callable) -> bool:
	if active == null or selection.is_empty():
		status.emit("select something first")
		return false
	var ids := selection.duplicate()
	return run(func() -> bool:
		var ok := true
		for object_id in ids:
			var spot := active.placement(object_id)
			ok = not spot.is_empty() and bool(action.call(object_id, spot)) and ok
		return ok)


# --- storage ---

func save() -> bool:
	return _report(active.save(), "saved") if active != null else false


func revert() -> bool:
	if active == null:
		return false
	_running = true
	var why := active.revert()
	_running = false
	_groups.erase(active.id())
	_undone.erase(active.id())
	_reload()
	return _report(why, "reverted")


func import_text(text: String) -> bool:
	if active == null:
		return false
	var why: Array[String] = [""]
	var ok := run(func() -> bool:
		why[0] = active.import_text(text)
		return why[0].is_empty())
	_report(why[0], "imported")
	return ok


func _report(why: String, done: String) -> bool:
	status.emit(done if why.is_empty() else why)
	return why.is_empty()


func set_brush(kind: String) -> void:
	brush = "" if kind == brush else kind
	tool_changed.emit()


func set_snap(on: bool, step: float = grid) -> void:
	snap_on = on
	grid = maxf(step, 0.0)
	tool_changed.emit()

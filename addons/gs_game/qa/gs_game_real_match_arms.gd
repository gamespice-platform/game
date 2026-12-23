extends RefCounted
## The arms gate inside a real-match capture (docs/real-match.md, "Arms gate"): measures every first-person frame with
## gs_game_arms_gate.gd and prints a REALMATCH_ARMS line, and runs the weapon-swap soak clip. [member rm] is the capture
## (a GSGameRealMatch); its hooks (_view_model_nodes, _swap_to, _held_weapon, ...) say what a game draws and how it swaps.

const ArmsGate := preload("gs_game_arms_gate.gd")
const SOAK_CLIP := "swap_soak"
## Walking after each swap before the frame: long enough for a draw to finish, so the frame shows the settled arms.
const SOAK_SETTLE := 1.2
## How long a draw runs before the soak interrupts it with another swap.
const SOAK_MID_DRAW := 0.15
const ROLES: Array[String] = ["fire", "reload", "aim", "crouch", "sprint"]
const STANCES: Array[String] = ["crouch", "sprint"]
## The view model's aim blend from which a frame counts as aiming: the key held is not it (the gun takes frames to come up and down).
const AIMED := 0.95

## The capture (GSGameRealMatch), untyped: its hooks are a subclass's overrides.
var rm
var gate: ArmsGate = ArmsGate.new()
var stance := "stand"
var ads := false
var _acts := {}


func _init(capture: Object) -> void:
	rm = capture


## The actions the soak presses, by role (fire, reload, aim, crouch, sprint): the first InputMap action ending in each, gs_fps_* first.
static func actions() -> Dictionary:
	var out := {}
	var names: Array[StringName] = InputMap.get_actions()
	names.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a).begins_with("gs_fps_") and not String(b).begins_with("gs_fps_"))
	for role in ROLES:
		for action in names:
			var n := String(action)
			if n.ends_with(role) and not n.contains("alt") and not n.contains("toggle"):
				out[role] = action
				break
	return out


## The weapon-swap soak: [param count] swaps in a [param rng_seed]ed random order over _swap_weapons, some right after a reload starts or
## interrupting another draw, each in a random stance with aim held or not, then [constant SOAK_SETTLE] s walking, one first-person frame
## and the arms gate on it. Arms that grow each swap drift from the weapon's first draw; a glove filling the view is over the coverage limit.
func soak(item: String, count: int, rng_seed: int) -> void:
	var weapons: PackedStringArray = rm._swap_weapons()
	if weapons.size() < 2:
		_fail("%s %s needs two weapons or more to swap between; the game lists %s" % [item, SOAK_CLIP, ",".join(weapons)])
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = rng_seed if rng_seed != 0 else int(Time.get_unix_time_from_system())
	print("%s: %s %s: %d swaps over %s, --soak-seed %d" % [rm._tag(), item, SOAK_CLIP, count, ",".join(weapons), rng.seed])
	var dir := "%s/%s/_frames/%s" % [rm.out_dir, item, SOAK_CLIP]
	DirAccess.make_dir_recursive_absolute(dir)
	rm._forget_route()
	rm._forget_cameras()
	_acts = actions()
	var last := weapons[rng.randi_range(0, weapons.size() - 1)]
	rm._asked = last
	var me: Node = await rm._arm(last)
	var counts := {}
	for i in count:
		if me == null or not rm._armed(me, last) or not rm._ready_to_film():
			me = await _ready_again(item, last, i)
			if me == null:
				return
		var next := _pick(rng, weapons, [last])
		var how: String = await _interrupt(me, rng, weapons, last, next)
		var stances: Array[String] = ["stand"]
		for st in STANCES:
			if _acts.has(st):
				stances.append(st)
		_hold_stance(stances[rng.randi_range(0, stances.size() - 1)], _acts.has("aim") and rng.randf() < 0.3)
		rm._asked = next
		if not await rm._swap_to(me, next):
			_fail("%s %s could not swap to %s (swap %d)" % [item, SOAK_CLIP, next, i])
			continue
		last = next
		var settled := 0.0
		while settled < SOAK_SETTLE:
			rm._steer(me)
			await rm._seconds(0.1)
			settled += 0.1
		# Headless draws nothing (no frame_post_draw, no image): the frame is the geometry alone (the arms soak suite).
		if DisplayServer.get_name() == "headless":
			await rm.process_frame
		else:
			await RenderingServer.frame_post_draw
			rm._save(dir, "f", i, rm.root)
		await measure(item, SOAK_CLIP, i, me, how)
		counts[next] = int(counts.get(next, 0)) + 1
	_hold_stance("stand", false)
	rm._release_inputs()
	print("%s: %s %s done: %s" % [rm._tag(), item, SOAK_CLIP, JSON.stringify(counts)])


func _pick(rng: RandomNumberGenerator, weapons: PackedStringArray, not_these: Array) -> String:
	var w := weapons[rng.randi_range(0, weapons.size() - 1)]
	while not_these.has(w):
		w = weapons[rng.randi_range(0, weapons.size() - 1)]
	return w


## A death, a Loading cover or a countdown: waits it out with the inputs let go and readies [param weapon] again; null when it cannot.
func _ready_again(item: String, weapon: String, i: int) -> Node:
	_hold_stance("stand", false)
	rm._release_inputs()
	if not await rm._until_ready(rm.LIVE_WAIT):
		_fail("%s %s was not ready to film within %.0f s (swap %d)" % [item, SOAK_CLIP, rm.LIVE_WAIT, i])
		return null
	var me: Node = await rm._arm(weapon)
	if me == null:
		_fail("%s %s could not ready %s again (swap %d)" % [item, SOAK_CLIP, weapon, i])
	return me


## Before the swap to [param next]: sometimes starts a reload (fire, then reload), sometimes starts drawing a third weapon; returns
## how the swap began, for the REALMATCH_ARMS line.
func _interrupt(me: Node, rng: RandomNumberGenerator, weapons: PackedStringArray, last: String, next: String) -> String:
	var roll := rng.randf()
	if roll < 0.2 and _acts.has("reload"):
		if _acts.has("fire"):
			rm._hold(_acts["fire"], true)
			await rm._seconds(0.3)
			rm._hold(_acts["fire"], false)
		rm._hold(_acts["reload"], true)
		await rm._seconds(0.05)
		rm._hold(_acts["reload"], false)
		await rm._seconds(0.2)
		return "mid-reload"
	if roll < 0.4 and weapons.size() > 2:
		var other := _pick(rng, weapons, [last, next])
		rm._asked = other
		if await rm._swap_to(me, other):
			await rm._seconds(SOAK_MID_DRAW)
		return "mid-draw of %s" % other
	return "settled"


func _hold_stance(to: String, aim: bool) -> void:
	stance = to
	ads = aim
	for st in STANCES:
		if _acts.has(st):
			rm._hold(_acts[st], to == st)
	if _acts.has("aim"):
		rm._hold(_acts["aim"], aim)


## The arms gate on the frame just saved: geometry always, pixels on a GPU (the frame with the layer, without it and with it again, the
## tree paused so only the layer changes; GS_ARMS_PIXELS=0 skips them), drift of the layer's size from this weapon's first draw, and
## whether the held weapon is drawn. Prints REALMATCH_ARMS; a frame over a limit counts an error.
func measure(item: String, clip: String, i: int, me: Node, how: String) -> void:
	var cam: Camera3D = rm.root.get_camera_3d()
	var nodes: Array[Node3D] = rm._view_model_nodes()
	if cam == null or nodes.is_empty():
		return
	var geo := gate.geometry(cam, nodes)
	var weapon: String = rm._held_weapon(me)
	var visible: Variant = null
	if rm._draws_weapon():
		var arms := ArmsGate.meshes(rm._arms_nodes())
		var held: Array[MeshInstance3D] = []
		for mi in ArmsGate.meshes(nodes):
			if not arms.has(mi):
				held.append(mi)
		visible = ArmsGate.on_screen(cam, held)
	var pixels := -1.0
	if DisplayServer.get_name() != "headless" and OS.get_environment("GS_ARMS_PIXELS") != "0":
		pixels = await _pixel_coverage(nodes)
	# Aiming is read off the drawn view model, so an action clip's aimed frames count too, not only the soak's held key.
	var aimed := ads or aim_of(nodes) >= AIMED
	var hands := -1.0
	if aimed and rm._draws_weapon() and not rm._arms_nodes().is_empty():
		hands = await _hands_coverage(cam, rm._arms_nodes())
	var dr: Array = gate.drift(weapon if not weapon.is_empty() else clip, ArmsGate.signature(nodes))
	var sample := {"item": item, "clip": clip, "frame": i, "slot": rm._weapon_slot(me), "weapon": weapon, "how": how, "stance": stance,
		"ads": aimed, "coverage": snappedf(pixels if pixels >= 0.0 else float(geo.coverage), 0.001), "geo_coverage": snappedf(float(geo.coverage), 0.001),
		"pixel_coverage": snappedf(pixels, 0.001), "near": snappedf(float(geo.near), 0.001), "min_depth": snappedf(float(geo.min_depth), 0.001),
		"drift": snappedf(float(dr[0]), 0.001), "drift_key": dr[1], "visible": visible}
	if hands >= 0.0:
		sample["hands"] = snappedf(hands, 0.001)
	var scoped: Variant = scoped_of(nodes)
	if scoped != null:
		sample["scoped"] = scoped
	var why := gate.verdict(sample)
	sample["ok"] = why.is_empty()
	sample["why"] = why
	print("REALMATCH_ARMS " + JSON.stringify(sample))
	if not why.is_empty():
		_fail("arms gate: %s %s frame %d (%s): %s" % [item, clip, i, how, why])


## The furthest along its aim-in any of [param nodes] is (a view model's `_aim_fraction`); 0 where none keeps one.
static func aim_of(nodes: Array[Node3D]) -> float:
	var out := 0.0
	for n in nodes:
		var v: Variant = n.get(&"_aim_fraction")
		if v is float:
			out = maxf(out, v)
	return out


## Whether a view model says it is looked through (a scope hides the gun or the arms by design); null where none can say.
static func scoped_of(nodes: Array[Node3D]) -> Variant:
	var out: Variant = null
	for n in nodes:
		for method: StringName in [&"is_scoped", &"arms_hidden_by_scope"]:
			if n.has_method(method):
				out = out == true or n.call(method) == true
	return out


## The share of the view the arms draw: none when hidden, else their pixels on a GPU and their geometry headless.
func _hands_coverage(cam: Camera3D, arms: Array[Node3D]) -> float:
	var shown: Array[Node3D] = []
	for n in arms:
		if n.is_visible_in_tree():
			shown.append(n)
	if shown.is_empty():
		return 0.0
	if DisplayServer.get_name() != "headless" and OS.get_environment("GS_ARMS_PIXELS") != "0":
		return await _pixel_coverage(shown)
	return float(gate.geometry(cam, shown).coverage)


func _pixel_coverage(nodes: Array[Node3D]) -> float:
	var tree: SceneTree = rm
	var was_paused := tree.paused
	tree.paused = true
	for _f in 2:
		await RenderingServer.frame_post_draw
	var with := tree.root.get_texture().get_image()
	var shown: Array[bool] = []
	for n in nodes:
		shown.append(n.visible)
		n.visible = false
	for _f in 2:
		await RenderingServer.frame_post_draw
	var without := tree.root.get_texture().get_image()
	for k in nodes.size():
		if is_instance_valid(nodes[k]):
			nodes[k].visible = shown[k]
	for _f in 2:
		await RenderingServer.frame_post_draw
	var again := tree.root.get_texture().get_image()
	tree.paused = was_paused
	return ArmsGate.pixel_coverage(with, without, again)


func _fail(msg: String) -> void:
	rm.errors += 1
	printerr("%s: %s" % [rm._tag(), msg])

extends SceneTree

## The player's own first-person view of every weapon for a game that draws it with zee's rig: the game's real client is
## started offline (its map, HUD, lighting and sound), its own rig is driven button by button, and each clip prints
## "VMCLIP <item> <clip> <first movie frame> <frames>" for gs_game_viewmodel_shot.sh to cut. A client that draws its own
## view model from the player's weapon (`_present_view_model`, murder-mystery) is driven through that instead.
##   -- --client=res://game/x.tscn [--items=a,b] [--only a,b] [--shard k/N]
## <item> is a weapon id or its model's file name; no --items captures every weapon under its model's name.

const COMMAND := "res://addons/gs_weapon/core/gs_weapon_command.gd"
const ART_TABLE := "res://addons/zee_weapons/art/zee_weapon_art_table.gd"
const ATTACK := 1 << 0
const ALT := 1 << 1
const RELOAD := 1 << 2
const AIM := 1 << 8

var _movie_frame := 0
var _client: Node
var _player: Object
var _rig: Object
var _command: Object
var _buttons := 0
var _slot := 0
var _tick := 0
var _driving := false


func _initialize() -> void:
	_run.call_deferred()


func _process(_delta: float) -> bool:
	_movie_frame += 1
	return false


func _physics_process(_delta: float) -> bool:
	if _driving and is_instance_valid(_rig):
		_tick += 1
		_command.buttons = _buttons
		_command.slot = _slot
		_command.yaw = _player.controller.state.yaw
		_command.pitch = _player.controller.state.pitch
		_rig.simulate_tick(_command, _tick)
	return false


static func _arg(args: PackedStringArray, key: String) -> String:
	for i in args.size():
		if args[i].begins_with(key + "="):
			return args[i].get_slice("=", 1)
		if args[i] == key and i + 1 < args.size():
			return args[i + 1]
	return ""


func _fail(why: String) -> void:
	print("WEAPON_LAB failed: ", why)
	quit(1)


func _frames(count: int) -> void:
	for i in count:
		await process_frame


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var scene := load(_arg(args, "--client")) as PackedScene
	if scene == null:
		_fail("--client names no scene: '%s'" % _arg(args, "--client"))
		return
	_client = scene.instantiate()
	for pair in [["force_offline", true], ["offline_bots", 0]]:
		if pair[0] in _client:
			_client.set(pair[0], pair[1])
	root.add_child(_client)

	# Up to two minutes of movie for the map, the player and the loading cover.
	var waited := 0
	while waited < 3600 and not _ready_to_play():
		await process_frame
		waited += 1
	if not _ready_to_play():
		_fail("the client never reached a playable player")
		return
	await _frames(90)

	_player = _client.get("player")
	_client.set_physics_process(false)
	var game = _client.get("game")
	if game is Node:
		(game as Node).set_physics_process(false)
	var health = _player.get("health")
	if health != null and "invulnerable" in health:
		health.invulnerable = true

	_make_audible()
	_join_armed_side()
	if _client.has_method(&"_present_view_model"):
		_face_the_longest_line()
		await _capture_held(args)
		return

	var catalogue = _rig_catalogue()
	if catalogue == null:
		return
	_command = (load(COMMAND) as Script).new()
	_face_the_longest_line()

	var picked := _pick(catalogue, args)
	_driving = true
	_tick = Engine.get_physics_frames() + 1000000
	for i in picked.size():
		await _capture(catalogue, picked[i][0], picked[i][1])
	print("WEAPON_LAB done: %d weapons" % picked.size())
	quit(0)


func _ready_to_play() -> bool:
	if _client.get("player") == null or root.get_camera_3d() == null:
		return false
	return not (_client.has_method(&"_covered") and _client.call(&"_covered"))


## A game with sides shows a view model only to the side that holds guns (Prop Hunt's hunters; a prop is third person).
func _join_armed_side() -> void:
	if not _client.has_method(&"is_hunter") or _client.call(&"is_hunter"):
		return
	var game = _client.get("game")
	game.sides[_player.player_id] = game.HUNTERS
	_client.call(&"_follow_side")


## The catalogue of the client's own rig, building the rig the way the client does when nothing has armed it yet.
func _rig_catalogue() -> Object:
	_rig = _client.get("weapons")
	# Playlot keeps its rig on the player and arms it from one of the sandbox's own definitions.
	if _rig == null and _client.has_method(&"_arm_zee"):
		for def in _client.get("playlot").weapons:
			if _client.call(&"_arm_zee", def):
				_rig = _player.get("zee_rig")
				break
	elif _rig == null and _client.has_method(&"_arm_locally"):
		var wants := 0
		for method in _client.get_method_list():
			if method.name == "_arm_locally":
				wants = method.args.size()
		if wants == 0:
			_client.call(&"_arm_locally")
		else:
			var table: Dictionary = (load(ART_TABLE) as Script).call(&"table")
			for id in table:
				_client.call(&"_arm_locally", id)
				_rig = _client.get("weapons")
				if _rig != null and _rig.current_def() != null:
					break
		_rig = _client.get("weapons")
	if _rig == null:
		_fail("the client built no weapon rig")
		return null
	return _rig.catalogue


## [[weapon id, [item names]]] of this shard: a wanted item is a weapon id, else the first weapon drawn with that model.
func _pick(catalogue: Object, args: PackedStringArray) -> Array:
	var table: Dictionary = (load(ART_TABLE) as Script).call(&"table")
	var ids: Array = Array(catalogue.ids())
	var model := {}
	for id in ids:
		var art = table.get(id)
		if art != null and str(art.model_path) != "":
			model[id] = str(art.model_path).get_file().get_basename()
	var wanted := _arg(args, "--items").split(",", false)
	if wanted.is_empty():
		for id in ids:
			if model.has(id) and not wanted.has(model[id]):
				wanted.append(model[id])
	var only := _arg(args, "--only").split(",", false)
	var items := {}
	for item in wanted:
		if not only.is_empty() and not only.has(item):
			continue
		var found: Variant = StringName(item) if ids.has(StringName(item)) else null
		if found == null:
			for id in ids:
				if model.get(id, "") == item:
					found = id
					break
		if found == null:
			print("VMSKIP %s all not in this game's weapon catalogue" % item)
			continue
		items.get_or_add(found, []).append(item)
		if model.get(found, item) != item:
			print("VMMODEL %s %s" % [item, model[found]])
	var shard := _arg(args, "--shard").split("/")
	var k := int(shard[0]) if shard.size() == 2 else 0
	var n := maxi(int(shard[1]), 1) if shard.size() == 2 else 1
	var picked := []
	var keys: Array = items.keys()
	for i in keys.size():
		if i % n == k:
			picked.append([keys[i], items[keys[i]]])
	return picked


func _face_the_longest_line() -> void:
	var camera := root.get_camera_3d()
	var space := camera.get_world_3d().direct_space_state
	var best_yaw: float = _player.controller.state.yaw
	var best := -1.0
	for step in 24:
		var yaw := step * 15.0 - 180.0
		var reach := 0.0
		# The middle and both edges of the view, so a doorway beside a near wall does not win.
		for off in [-25.0, 0.0, 25.0]:
			var to := camera.global_position + Basis(Vector3.UP, deg_to_rad(yaw + off)) * Vector3.FORWARD * 40.0
			var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(camera.global_position, to))
			reach += camera.global_position.distance_to(hit.position) if not hit.is_empty() else 40.0
		if reach > best:
			best = reach
			best_yaw = yaw
	var sampler = _client.get("_sampler")
	if sampler != null and sampler.has_method(&"look_at_angles"):
		sampler.call(&"look_at_angles", best_yaw, 0.0)
	_player.controller.state.yaw = best_yaw
	_player.controller.state.pitch = 0.0


func _view() -> Object:
	return _rig.view_model()


## Puts exactly [param id] in hand, plus one weapon of another slot to holster to.
func _hold(catalogue: Object, id: StringName) -> bool:
	var arsenal = _rig.arsenal
	arsenal.carry = null
	_buttons = 0
	arsenal.clear()
	if not _rig.give(id).ok:
		return false
	_slot = catalogue.get_def(id).slot
	return true


func _other_slot(catalogue: Object, id: StringName) -> bool:
	var slot: int = catalogue.get_def(id).slot
	for other in catalogue.ids():
		if catalogue.get_def(other).slot != slot and _rig.give(other).ok:
			return true
	return false


func _refill(magazine: int) -> void:
	var held = _rig.arsenal.current()
	if held == null:
		return
	held.magazine = magazine
	if held.def.ammo_type != &"":
		var pool = _rig.arsenal.ammo()
		pool.set_count(held.def.ammo_type, maxi(pool.cap(held.def.ammo_type), held.def.magazine))


## Runs [param steps] ([frame, Callable]) over [param length] movie frames, or until [param until] holds, and names the clip.
func _clip(items: Array, clip: String, length: int, steps: Array = [], until := Callable()) -> void:
	var first := _movie_frame
	var f := 0
	var after := 0
	while f < length:
		for step in steps:
			if step[0] == f:
				(step[1] as Callable).call()
		await process_frame
		f += 1
		if until.is_valid() and f > 15:
			after = after + 1 if until.call() else 0
			if after >= 20:
				break
	for item in items:
		print("VMCLIP %s %s %d %d" % [item, clip, first, _movie_frame - first])


func _capture(catalogue: Object, id: StringName, items: Array) -> void:
	if not _hold(catalogue, id):
		for item in items:
			print("VMSKIP %s all the client's rig would not take %s" % [item, id])
		return
	# The server-side copy of the weapon too: a game's shot sound is chosen by what that one holds.
	var game = _client.get("game")
	if game is Object and game.has_method(&"arm"):
		game.call(&"arm", _player, id)
	var def = catalogue.get_def(id)
	var clip_size: int = def.magazine
	await _frames(45)
	await _clip(items, "idle", 36)

	_hold(catalogue, id)
	await _clip(items, "draw", 36)
	await _frames(15)

	var press := func(button: int) -> void: _buttons |= button
	var release := func(button: int) -> void: _buttons &= ~button
	await _clip(items, "fire", 66, [
		[2, press.bind(ATTACK)], [22, release.bind(ATTACK)],
		[32, press.bind(ATTACK)], [35, release.bind(ATTACK)],
		[44, press.bind(ATTACK)], [47, release.bind(ATTACK)],
	])
	_buttons = 0
	await _frames(45)

	if clip_size > 0:
		_refill(clip_size)
		var sights := _view()
		# A client hands its own aim key to the view every frame: hold ours after it, before the view runs.
		var hold := AimHold.new()
		hold.view = sights
		hold.process_priority = -5
		_client.process_priority = -10
		root.add_child(hold)
		await _clip(items, "ads", 54, [
			[3, func() -> void:
				_buttons |= AIM
				hold.held = true
				sights.aim(true)],
			[22, press.bind(ATTACK)], [25, release.bind(ATTACK)],
			[36, func() -> void:
				_buttons &= ~AIM
				hold.held = false
				sights.aim(false)],
		])
		hold.queue_free()
		await _frames(30)
		var done := func() -> bool: return not _rig.arsenal.is_reloading()
		for row in [["reload_tactical", maxi(clip_size / 2, 1)], ["reload_empty", 0]]:
			_refill(row[1])
			if clip_size <= 1 and row[0] == "reload_tactical":
				continue
			await _clip(items, row[0], 300, [[6, press.bind(RELOAD)], [12, release.bind(RELOAD)]], done)
			await _frames(20)
		_refill(clip_size)
		await _clip(items, "melee", 40, [[2, press.bind(ALT)], [8, release.bind(ALT)]])
		await _frames(20)

	var view := _view()
	await _clip(items, "sprint", 48, [
		[2, func() -> void: view.set_sprinting(true)],
		[34, func() -> void: view.set_sprinting(false)],
	])
	await _frames(15)
	if view.inspect():
		await _clip(items, "inspect", 240, [], func() -> bool: return view.inspect_fraction() >= 1.0)
	await _frames(15)

	if _other_slot(catalogue, id):
		_slot = def.slot
		await _frames(45)
		var away := 0
		for s: int in _rig.arsenal.slots():
			if s != def.slot:
				away = s
		await _clip(items, "holster", 36, [[3, func() -> void: _slot = away]])


## A game whose client builds the view model each frame from `player.weapon_id` and jabs it when `player.attacks`
## moves; its draw and hit sounds are the client's own `audio`. Items are the weapon's id and its model's file name.
## Movie Maker mixes audio on the Dummy driver, where GameSpice Audio builds its silent sink:
## give every manager the device sink the game has on a real machine, stand-ins included.
func _make_audible() -> void:
	var classes := {}
	for entry in ProjectSettings.get_global_class_list():
		classes[String(entry["class"])] = String(entry["path"])
	if not classes.has("GSAudioSinkGodot"):
		return
	var managers: Array[Node] = []
	var pending: Array[Node] = [root]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		pending.append_array(node.get_children(true))
		if "catalogue" in node and "sink" in node and node.sink != null and node.sink.sink_name() == "null":
			managers.append(node)
	for manager in managers:
		manager.sink = (load(classes["GSAudioSinkGodot"]) as Script).new(manager, manager.voices)
		var owner := manager.get_parent()
		if owner != null and owner.has_method(&"sound_recipes"):
			manager.sink.bank = (load(classes["GSAudioSynth"]) as Script).call(&"bank", manager.catalogue, owner.sound_recipes())
		var _missing = manager.mixer.apply_to_buses()
		if manager.limit_master and classes.has("GSAudioLoudness"):
			(load(classes["GSAudioLoudness"]) as Script).call(&"install_limiter")
		print("WEAPON_LAB audio: %s made audible" % manager.get_path())


func _capture_held(args: PackedStringArray) -> void:
	var weapons := load((_client.get_script() as Script).resource_path.get_base_dir().path_join("mm_weapons.gd")) as Script
	if weapons == null:
		_fail("the client draws its own view model and has no weapon list beside it")
		return
	var table: Dictionary = (load(ART_TABLE) as Script).call(&"table")
	var wanted := _arg(args, "--items").split(",", false)
	var only := _arg(args, "--only").split(",", false)
	var held: Array = weapons.get_script_constant_map()["TABLE"].keys()
	held.append(weapons.get_script_constant_map()["GUN"])
	var picked := []
	for id: StringName in held:
		var gun: bool = id == weapons.get_script_constant_map()["GUN"]
		var art = table.get(weapons.get_script_constant_map()["GUN_ART"] if gun else id)
		if art == null or str(art.model_path) == "":
			continue
		var names := [str(art.model_path).get_file().get_basename()]
		if not gun and not names.has(String(id)):
			names.append(String(id))
		var items := names.filter(func(item: String) -> bool:
			return (wanted.is_empty() or wanted.has(item)) and (only.is_empty() or only.has(item)))
		if not items.is_empty():
			picked.append([id, items])
		for item: String in items:
			if item != names[0]:
				print("VMMODEL %s %s" % [item, names[0]])
	var shard := _arg(args, "--shard").split("/")
	var k := int(shard[0]) if shard.size() == 2 else 0
	var n := maxi(int(shard[1]), 1) if shard.size() == 2 else 1
	var audio = _client.get("audio")
	var count := 0
	for i in picked.size():
		if i % n != k:
			continue
		count += 1
		var id: StringName = picked[i][0]
		var items: Array = picked[i][1]
		var gun: bool = id == weapons.get_script_constant_map()["GUN"]
		var put := func(out: bool) -> void:
			_player.has_gun = out and gun
			_player.weapon_drawn = out and not gun
			if not gun:
				_player.weapon_id = id
		put.call(false)
		await _frames(30)
		await _clip(items, "draw", 36, [[3, put.bind(true)]])
		await _frames(30)
		await _clip(items, "idle", 36)
		var strike := func() -> void:
			_player.attacks += 1
			if audio == null:
				return
			var camera := root.get_camera_3d()
			var ahead := camera.global_position - camera.global_basis.z * 1.5
			if gun:
				audio.play_flat(&"gunshot_near")  # the client plays this id from gs-sim (murder/shot_view.rs)
			else:
				audio.on_stab(ahead, false)
		await _clip(items, "fire" if gun else "melee", 45, [[3, strike], [27, strike]])
		await _frames(15)
		await _clip(items, "holster", 30, [[3, put.bind(false)]])
	print("WEAPON_LAB done: %d weapons" % count)
	quit(0)


class AimHold extends Node:
	var view: Object
	var held := false

	func _process(_delta: float) -> void:
		if held and is_instance_valid(view):
			view.aim(true)

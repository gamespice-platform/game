class_name GSGameRealMatch
extends SceneTree

## The real-match capture every game shares (docs/real-match.md: args, hooks, frames, the arms gate): the shipped client, offline, playing a real
## map with bots, one clip per item; frames in <out>/<map>_<mode>_<tier>/_frames/<clip>/{f,t,o}_NNN.jpg, each first-person one measured by
## the arms gate (REALMATCH_ARMS). A game extends it in tools/real_match.gd; tools/real_match.sh drives it. Tool-only: no API level.

## Frames per clip and the game-time gap between them (about 0.3 s each with the behind-view wait): ~9 s of play, encoded at --encode-fps 4.
const FRAMES := 30
const FRAME_GAP := 0.1
const BEHIND_WAIT := 0.2
## How long after the fire press a melee weapon's first-person frame waits (seconds), and which clips are melee by default: a swing is
## still on its first frames one frame after the press, and the shot would catch the hand at rest. --melee-wait=0 turns the wait off.
const MELEE_WAIT := 0.12
const MELEE_CLIPS: Array[String] = ["knife"]
## An outside camera kept closer than this (metres, times _body_scale) to the chest is inside the player's own head: every planned spot was cut
## (a cabin, a corridor), so it looks along the most open heading instead (Placement.widest).
const INSIDE := 0.9
## The opponent camera (the rubric's third view) stands in front of the player at eye height: Placement.front_spots.
## How far (radians seen from above) last frame's opponent spot may lie from this frame's first front spot and still be kept: an
## opponent stays in front, so one kept while the player turned away ends up beside or behind him.
const OPPONENT_KEEP := 0.9
const LIVE_WAIT := 60.0
## How long the start may take to turn the player off a wall, and how long the first frame waits for the lit, settled scene (seconds).
const CLEAR_WAIT := 4.0
const SETTLE_WAIT := 12.0
## A player this far (metres, times _body_scale) from where last frame's camera target was has been teleported (a fall, a respawn).
const TELEPORT := 8.0
## Behind-right's spots in the player's frame (+Z is behind): behind-right, behind-left, above-behind, then the two in front, which are
## only a last resort (a camera facing the player is not "behind-right").
const BEHIND_SPOTS: Array[Vector3] = [Vector3(1.4, 1.5, 2.2), Vector3(-1.4, 1.5, 2.2), Vector3(0.0, 2.2, 1.2), Vector3(1.6, 1.4, -2.0), Vector3(-1.6, 1.4, -2.0)]
## Look-action deflection per degree of turn still to make: a 90-degree turn is a full stick, a few degrees a light touch.
const FULL_TURN := 90.0
const Route := preload("gs_game_real_match_route.gd")
const Placement := preload("gs_game_real_match_camera.gd")
const Arms := preload("gs_game_real_match_arms.gd")
const Burst := preload("gs_game_real_match_burst.gd")
## The weapon-swap soak's clip name.
const SOAK_CLIP := Arms.SOAK_CLIP
## The client properties the default view-model hooks read (the family's names).
const VIEW_MODEL_PROPS: Array[StringName] = [&"view_model", &"view_arms"]

var out_dir := "screenshots/real_match"
var maps: PackedStringArray = []
var modes: PackedStringArray = []
var tiers: PackedStringArray = ["default", "low"]
var clips: PackedStringArray = []
var bots := 4
var map_count := 2
## A folder of staged map packs (<id>/<id>.json, .bin, worlds/<id>/), mounted as delivered packs instead of fetched.
var local_packs := ""
## --poi x,y,z or --poi NAME[#N]: the opponent view is a close-up of this world point instead. A NAME is a stand-in id (lib/dm_carsedan) or
## model name; the point is the Nth (default first) matching node's position in the loaded world (a prop record's "at" is in the map file's frame).
var poi := Vector3.INF
var poi_name := ""
var errors := 0
var client: Node = null
var behind_camera: Camera3D = null
var opponent_camera: Camera3D = null
var _behind_view: SubViewport = null
var _opponent_view: SubViewport = null
var _spot := 0
## Each outside camera's offset from the target last frame (INF: none yet), and the target then: the next frame glides from them
## (Placement.glide) unless the player was teleported (a fall, a respawn), when the cameras cut at once.
var _behind_off := Vector3.INF
var _opponent_off := Vector3.INF
var _last_target := Vector3.INF
## The facing this frame's two placements share (NAN: read it now): the third-person toggle between them may move the window's camera.
var _frame_yaw := NAN
var _route: RefCounted = Route.new()
## Swaps the swap_soak clip makes (0: no soak) and its seed (0: from the clock, printed so a failure replays).
var soak := 0
var soak_seed := 0
## Seconds a melee clip waits after the press before its first-person frame (0: none), and the clips that are melee (--melee-wait, --melee-clips).
var melee_wait := MELEE_WAIT
var melee_clips: PackedStringArray = PackedStringArray(MELEE_CLIPS)
var _arms: Arms = Arms.new(self)
## The first-person burst (gs_game_real_match_burst.gd): the clips that get one (default: the melee clips; "all"; empty: none), how many
## presses per clip, frames per burst and their fps (--burst-clips, --burst-count, --burst-frames, --burst-fps). --fps is the run's fixed fps
## (the shot script passes it; 0: measured).
var burst_clips: PackedStringArray = PackedStringArray(MELEE_CLIPS)
var burst_count := Burst.COUNT
var burst_frames := Burst.FRAMES
var burst_fps := Burst.FPS
var capture_fps := 0.0
## The burst actions pressed (released before) by this frame's drive, and the bursts this clip has had.
var _pressed: Array[StringName] = []
var _bursts := 0
## The image the last [method _save] wrote, for the burst's flash check.
var _saved_image: Image = null
## The weapon last asked for: what each REALMATCH_ARMS line reports by default.
var _asked := ""


# Hooks a game overrides

## The client scene's path (the shipped main scene).
func _scene() -> String:
	return String(ProjectSettings.get_setting("application/run/main_scene", ""))


## Default modes when --modes is absent.
func _default_modes() -> PackedStringArray:
	return PackedStringArray(["ffa"])


## Default clip names when --weapons is absent: the weapon ids to hold, or ["play"] for a game with none.
func _default_clips() -> PackedStringArray:
	return PackedStringArray(["play"])


## Scratch settings so the run leaves the player's saved ones alone; keep the result alive.
func _scratch() -> Variant:
	return null


## Sets the exports that make [param c] play offline with bots before it enters the tree.
func _configure_client(c: Node) -> void:
	c.set("force_offline", true)
	c.set("mouse_capture_override", true)
	c.set("offline_bots", bots)


## Mounts one staged pack as a delivered one; the default refuses (a game with local-pack support overrides it).
func _mount_pack(_id: String, _dir: String) -> GSResult:
	return GSResult.fail("no_local_packs", "this game's real_match.gd does not mount --local-packs")


## The map ids to play when --maps is absent and no pack is mounted. Default: the client's `map_menu_rows()` entries named `map:<id>`.
func _default_maps() -> PackedStringArray:
	var out := PackedStringArray()
	if not client.has_method(&"map_menu_rows"):
		# A game with no map picker plays the map it boots into.
		out.append("boot")
		return out
	for row: Variant in client.call(&"map_menu_rows"):
		var id := str((row as Dictionary).get("id", ""))
		if id.begins_with("map:"):
			out.append(id.trim_prefix("map:"))
		if out.size() >= map_count:
			break
	return out


## Changes the running client to [param map_id] under [param mode]; returns the result.
func _change_map(map_id: String, mode: String) -> GSResult:
	if not client.has_method(&"change_from_menu"):
		return GSResult.success(null)
	return await client.change_from_menu(StringName("map:" + map_id), StringName(mode))


## Applies the tier's settings to the booted client (the default tier is the build's own: nothing).
func _apply_tier(_tier: String) -> void:
	pass


## Whether the match is live with the player alive. Default: client.player alive and client.game.match_node LIVE.
func _is_live() -> bool:
	var g: Object = client.get("game")
	var p: Object = client.get("player")
	if p == null or not is_instance_valid(p) or g == null or g.get("match_node") == null:
		return false
	return _alive(p) and g.match_node.is_live()


## Readies [param clip] (holds the weapon). Returns the player node, or null to skip the clip.
func _arm(_clip: String) -> Node:
	if not await _live(LIVE_WAIT):
		return null
	return client.get("player")


## Whether a frame may be filmed now: the load gate open (no Loading cover) and the match live. A game adds its own phases where the
## player cannot play yet (a blindfold, a countdown); the clip waits, frames uncounted, until this holds.
func _ready_to_film() -> bool:
	var gate: Object = client.get("gate")
	if gate != null and gate.has_method(&"is_open") and not gate.is_open():
		return false
	return _is_live()


## Whether [param clip] is a melee weapon, whose swing the first-person frame must wait for. Default: it is in [member melee_clips].
func _is_melee(_me: Node, clip: String) -> bool:
	return melee_clips.has(clip)


## Multiples of the melee wait per frame: a fixed wait caught every swing at its raised peak, so a 4 fps sheet read as a knife parked
## high for seconds (FC knife round 5). Frame [param i] waits [param wait] times PHASES[i % size], spreading the samples over the whole swing.
const MELEE_PHASES: Array[float] = [1.0, 2.0, 3.0, 0.5, 4.0, 1.5]


## The seconds to wait between the fire press and the first-person shot of frame [param i]: [param wait] scaled by that frame's phase for
## a melee clip, else none; never negative.
static func melee_delay(is_melee: bool, wait: float, i: int = 0) -> float:
	return maxf(wait, 0.0) * MELEE_PHASES[posmod(i, MELEE_PHASES.size())] if is_melee else 0.0


## Whether [param clip] gets a first-person burst after its presses. Default: it is in [member burst_clips], or that holds "all"; a
## game's action clip (<weapon>@<action>) also when its weapon is named.
func _is_burst_clip(_me: Node, clip: String) -> bool:
	return burst_clips.has("all") or burst_clips.has(clip) or (clip.contains("@") and burst_clips.has(clip.get_slice("@", 0)))


## Whether [param me] is still in the state [method _arm] left it (alive, same weapon).
func _armed(me: Node, _clip: String) -> bool:
	return me != null and is_instance_valid(me) and _alive(me) and me == client.get("player")


## Drives the player for frame [param i] of a clip so the clip shows play, not a standing still: called once per frame, before the shot.
## Default: [method _drive_inputs] (jump, fire) and [method _steer] (walk a route across the map) with the family's gs_fps_* actions (a game
## with other controls overrides this).
func _drive(me: Node, i: int) -> void:
	_drive_inputs(i)
	_steer(me)


## Walks [param me] along the route (gs_game_real_match_route.gd: the nav mesh under the player, else the most open heading): turns the
## view toward the next waypoint with the analogue look actions, proportionally, and walks while it faces it; backs off when stuck.
func _steer(me: Node) -> void:
	if not me is Node3D or not InputMap.has_action(&"gs_fps_forward"):
		return
	var cam := root.get_camera_3d()
	var forward := -cam.global_basis.z if cam != null else -(me as Node3D).global_basis.z
	var s: Dictionary = _route.step(me as Node3D, forward, _body_scale())
	_hold(&"gs_fps_forward", bool(s.forward))
	_hold(&"gs_fps_back", bool(s.back))
	var turn := float(s.turn)
	var strength := clampf(absf(turn) / FULL_TURN, 0.0, 1.0) if absf(turn) > 4.0 else 0.0
	_look(&"gs_fps_look_left", strength if turn > 0.0 else 0.0)
	_look(&"gs_fps_look_right", strength if turn < 0.0 else 0.0)


## Holds a look action at [param strength] (0 releases it), adding the action when the project has none: the controller reads it if
## present (GSFpsSampler's analogue look) and nothing else binds it.
func _look(action: StringName, strength: float) -> void:
	if not InputMap.has_action(action):
		if strength <= 0.0:
			return
		InputMap.add_action(action)
	if strength > 0.0:
		Input.action_press(action, strength)
	else:
		Input.action_release(action)


## Whether a player node is alive: its is_alive() when it has one, else it is simply in the tree (a game without a death state).
func _alive(p: Object) -> bool:
	return bool(p.call(&"is_alive")) if p.has_method(&"is_alive") else true


## Holds forward, taps jump now and then and holds fire in bursts, by whichever of the actions the InputMap has. Steering is
## [method _steer]'s: no strafe or look sweep here (a blind sweep is what pressed the player into walls).
func _drive_inputs(i: int) -> void:
	_hold(&"gs_fps_forward", true)
	_hold(&"gs_fps_sprint", false)
	_hold(&"gs_fps_left", false)
	_hold(&"gs_fps_right", false)
	_hold(&"gs_fps_jump", i % 9 == 8)
	for action in InputMap.get_actions():
		if String(action).ends_with("fire"):
			_hold(action, (i / 3) % 3 != 2)


func _hold(action: StringName, on: bool) -> void:
	if not InputMap.has_action(action):
		return
	if on and not Input.is_action_pressed(action) and Burst.is_burst_action(action) and not _pressed.has(action):
		_pressed.append(action)
	if on:
		Input.action_press(action)
	else:
		Input.action_release(action)


## A melee weapon swings once per press (semi), so fire held across frames swung only on the first: the outside views
## then never showed an attack (FC knife judge D5, every behind-right frame but two). Let go after each frame's shots,
## so the next held frame is a fresh press and swings in front of the outside cameras too.
func _release_melee_fire(me: Node, clip: String) -> void:
	if not _is_melee(me, clip):
		return
	for action in InputMap.get_actions():
		if String(action).ends_with("fire"):
			Input.action_release(action)


## Lets go of everything [method _drive_inputs] holds.
func _release_inputs() -> void:
	for action in InputMap.get_actions():
		var n := String(action)
		if n.begins_with("gs_fps_") or n.ends_with("fire"):
			Input.action_release(action)
	_route.reset()
	_pressed.clear()


## The games' view toggle shouts "first person"/"third person" on the HUD; clears it so it is not in the next frame.
func _clear_toast() -> void:
	var hud: Variant = client.get("hud")
	if hud is Object and (hud as Object).has_method(&"shout"):
		(hud as Object).call(&"shout", "", 0.0)


## Switches the client's third person on or off (the behind-right view needs the body drawn).
func _third_person(on: bool) -> void:
	if client.has_method(&"_set_third_person"):
		client.call(&"_set_third_person", on)
	elif client.get("third_person") != null and bool(client.get("third_person")) != on:
		# The games' own toggle (view rules may refuse it); without one, the flag and the camera placement.
		if client.has_method(&"toggle_view"):
			client.call(&"toggle_view")
		else:
			client.set("third_person", on)
			if client.has_method(&"_place_camera"):
				client.call(&"_place_camera")


## Checks the HUD against what is drawn for [param clip] and prints a REALMATCH line; counts an error on mismatch. Default: nothing to check.
func _check_hud(_item: String, _clip: String, _me: Node) -> void:
	pass


## The first-person view-model and arms layer the arms gate measures: every node of it that is drawn now. Default: the client's view_model
## and view_arms (the family's names; a kill view's own arms are not drawn while the player plays). Empty: nothing to measure.
func _view_model_nodes() -> Array[Node3D]:
	var out: Array[Node3D] = []
	for prop in VIEW_MODEL_PROPS:
		var n: Variant = client.get(prop)
		if n is Node3D and is_instance_valid(n) and (n as Node3D).is_visible_in_tree():
			out.append(n as Node3D)
	return out


## The arms alone (their meshes are not the weapon). Default: the client's view_arms.
func _arms_nodes() -> Array[Node3D]:
	var out: Array[Node3D] = []
	var n: Variant = client.get(&"view_arms")
	if n is Node3D and is_instance_valid(n):
		out.append(n as Node3D)
	return out


## Whether the game draws a held weapon in first person (the arms gate then checks one is on screen). Default: the client has a view_model.
func _draws_weapon() -> bool:
	var n: Variant = client.get(&"view_model")
	return n is Node3D and is_instance_valid(n)


## The weapons the swap soak cycles. Default: the clip list's weapon ids. A game lists its whole loadout (every slot).
func _swap_weapons() -> PackedStringArray:
	var out := PackedStringArray()
	for c in clips:
		if c != SOAK_CLIP and c != "play" and not out.has(c):
			out.append(c)
	return out


## Swaps [param me] to [param weapon] at once (no settle: the soak interrupts draws on purpose); false when it cannot. Default:
## [method _arm], which may wait.
func _swap_to(_me: Node, weapon: String) -> bool:
	var n: Node = await _arm(weapon)
	return n != null


## The weapon [param me] holds now, for the REALMATCH_ARMS line. Default: the one last asked for.
func _held_weapon(_me: Node) -> String:
	return _asked


## The slot [param me] holds now ("" when the game has no slots).
func _weapon_slot(_me: Node) -> String:
	return ""


## Label for diagnostics and errors.
func _tag() -> String:
	return "real_match"


# The run

func _initialize() -> void:
	# `--flag=value`: a bare value after `--flag` would be taken by a game's drop intake for a map path.
	var args: PackedStringArray = []
	for a in OS.get_cmdline_user_args():
		args.append_array(a.split("=", true, 1) if a.begins_with("--") else PackedStringArray([a]))
	modes = _default_modes()
	clips = _default_clips()
	for i in args.size():
		var next := args[i + 1] if i + 1 < args.size() else ""
		match args[i]:
			"--out": out_dir = next
			"--maps": maps = next.split(",", false)
			"--map-count": map_count = next.to_int()
			"--modes": modes = next.split(",", false)
			"--tiers": tiers = next.split(",", false)
			"--weapons", "--clips": clips = next.split(",", false)
			"--bots": bots = next.to_int()
			"--local-packs": local_packs = next
			"--melee-wait": melee_wait = next.to_float()
			"--melee-clips": melee_clips = next.split(",", false)
			"--burst-clips": burst_clips = next.split(",", false)
			"--burst-count": burst_count = next.to_int()
			"--burst-frames": burst_frames = next.to_int()
			"--burst-fps": burst_fps = next.to_int()
			"--fps": capture_fps = next.to_float()
			"--soak": soak = next.to_int()
			"--soak-seed": soak_seed = next.to_int()
			"--poi":
				var xyz := next.split(",")
				if xyz.size() == 3 and xyz[0].is_valid_float() and xyz[1].is_valid_float() and xyz[2].is_valid_float():
					poi = Vector3(xyz[0].to_float(), xyz[1].to_float(), xyz[2].to_float())
				elif not next.is_empty():
					poi_name = next
	if soak > 0 and not clips.has(SOAK_CLIP):
		clips.append(SOAK_CLIP)
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	var _keep: Variant = _scratch()
	var packed := _mount_local_packs()
	if maps.is_empty() and not packed.is_empty():
		maps = packed
	var done := 0
	for tier in tiers:
		for mode in modes:
			await _boot(tier)
			var picks := maps
			if picks.is_empty():
				picks = _default_maps()
				if picks.is_empty():
					errors += 1
					printerr("%s: the map picker lists no maps" % _tag())
			for map_id in picks:
				var item := "%s_%s_%s" % [map_id, mode, tier]
				var changed: GSResult = await _change_map(map_id, mode)
				if not changed.ok:
					errors += 1
					printerr("%s: change to %s failed: %s" % [_tag(), map_id, str(changed.error)])
					continue
				await _seconds(2.0)
				if not await _live(LIVE_WAIT):
					errors += 1
					printerr("%s: %s did not reach a live match" % [_tag(), item])
					continue
				for clip in clips:
					await _clip(item, clip)
					done += 1
			client.queue_free()
			await process_frame
	print("VISUALQA_DONE %d clips, %d errors" % [done, errors])
	quit(1 if errors > 0 else 0)


## Mounts every pack under [member local_packs] (project-relative or absolute); returns the ids mounted.
func _mount_local_packs() -> PackedStringArray:
	var ids := PackedStringArray()
	if local_packs.is_empty():
		return ids
	var base := local_packs if local_packs.is_absolute_path() else ProjectSettings.globalize_path("res://").path_join(local_packs)
	for id in DirAccess.get_directories_at(base):
		var added: GSResult = _mount_pack(id, base.path_join(id))
		if added.ok:
			ids.append(id)
			print("%s: mounted local pack %s from %s" % [_tag(), id, base.path_join(id)])
		else:
			errors += 1
			printerr("%s: local pack %s refused: %s" % [_tag(), id, str(added.error)])
	if ids.is_empty():
		errors += 1
		printerr("%s: --local-packs %s holds no mountable pack" % [_tag(), local_packs])
	return ids


func _boot(tier: String) -> void:
	client = (load(_scene()) as PackedScene).instantiate()
	_configure_client(client)
	root.add_child(client)
	_behind_view = _view()
	behind_camera = _behind_view.get_child(0) as Camera3D
	_opponent_view = _view()
	opponent_camera = _opponent_view.get_child(0) as Camera3D
	var gate: Object = client.get("gate")
	var waited := 0.0
	while (gate == null or not gate.is_open()) and waited < LIVE_WAIT:
		await _seconds(0.25)
		waited += 0.25
		gate = client.get("gate")
	await _live(LIVE_WAIT)
	await _apply_tier(tier)


func _live(limit: float) -> bool:
	var waited := 0.0
	while waited < limit:
		if _is_live():
			return true
		await _seconds(0.25)
		waited += 0.25
	return false


func _seconds(sec: float) -> void:
	await create_timer(sec).timeout


func _view() -> SubViewport:
	var view := SubViewport.new()
	view.size = root.size
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	view.world_3d = root.world_3d
	root.add_child(view)
	var cam := Camera3D.new()
	cam.fov = 60.0
	view.add_child(cam)
	return view


## One clip: readied, settled, then FRAMES frames of the three views and the HUD check.
func _clip(item: String, clip: String) -> void:
	if clip == SOAK_CLIP:
		await _arms.soak(item, soak, soak_seed)
		return
	_asked = clip
	var me: Node = await _arm(clip)
	if me == null:
		print("VISUALQA " + JSON.stringify({"item": item, "clip": clip, "status": "skip", "why": "%s could not be readied" % clip}))
		return
	var dir := "%s/%s/_frames/%s" % [out_dir, item, clip]
	DirAccess.make_dir_recursive_absolute(dir)
	_route = Route.new()
	_forget_cameras()
	_bursts = 0
	await _clear_start(me)
	if not await _settle(SETTLE_WAIT):
		errors += 1
		printerr("%s: %s %s: the scene did not settle (lit and still) within %.0f s" % [_tag(), item, clip, SETTLE_WAIT])
	for i in FRAMES:
		# A bot's kill sends the player to the kill view and back: ready again, so every frame is the live view.
		if not _armed(me, clip):
			me = await _arm(clip)
			if me == null:
				errors += 1
				return
		# A Loading cover, a blindfold or a countdown is not play: wait it out with the inputs let go, then film on.
		if not _ready_to_film():
			_release_inputs()
			if not await _until_ready(LIVE_WAIT):
				errors += 1
				printerr("%s: %s %s was not ready to film within %.0f s (frame %d)" % [_tag(), item, clip, LIVE_WAIT, i])
				return
			if not _armed(me, clip):
				me = await _arm(clip)
				if me == null:
					errors += 1
					return
		_pressed.clear()
		_drive(me, i)
		# A burst films the swing itself, so this frame's shot need not wait for it.
		var swing := 0.0 if await _burst(item, clip, i, dir, me) else melee_delay(_is_melee(me, clip), melee_wait, i)
		if swing > 0.0:
			await _seconds(swing)
		_frame_yaw = _view_yaw(me as Node3D)
		_place_outside(me)
		await RenderingServer.frame_post_draw
		_save(dir, "f", i, root)
		await _arms.measure(item, clip, i, me, "play")
		# Behind-right and the opponent show the player as everyone else sees them: the first-person body has no head or arms on purpose,
		# and its viewmodel would float in their view.
		_third_person(true)
		await _seconds(BEHIND_WAIT)
		_place_outside(me)
		await RenderingServer.frame_post_draw
		_save(dir, "t", i, _behind_view)
		_save(dir, "o", i, _opponent_view)
		_frame_yaw = NAN
		_third_person(false)
		_clear_toast()
		_release_melee_fire(me, clip)
		await _seconds(FRAME_GAP)
	print("REALMATCH_ROUTE " + JSON.stringify({"item": item, "clip": clip, "source": _route.source, "travelled": snappedf(_route.travelled, 0.1),
		"replans": _route.replans, "stuck": _route.stuck}))
	_release_inputs()
	_check_hud(item, clip, me)


## After a press in frame [param i] of a burst clip (the first [member burst_count] of them): [member burst_frames] first-person frames at
## [member burst_fps] into <dir>/burst_<i>/b_NNN.jpg and a REALMATCH_BURST line. True when it ran.
func _burst(item: String, clip: String, i: int, dir: String, me: Node) -> bool:
	if _pressed.is_empty() or _bursts >= burst_count or burst_frames <= 0 or not _is_burst_clip(me, clip):
		return false
	_bursts += 1
	var sub := "%s/burst_%03d" % [dir, i]
	DirAccess.make_dir_recursive_absolute(sub)
	var headless := DisplayServer.get_name() == "headless"
	var saved := [0]
	var lumas := PackedFloat32Array()
	var shoot := func(k: int) -> void:
		if headless:
			return
		_saved_image = null
		_save(sub, "b", k, root)
		lumas.append(Burst.luma(_saved_image))
		if FileAccess.file_exists("%s/b_%03d.jpg" % [sub, k]):
			saved[0] += 1
	var r: Dictionary = await Burst.capture(self, burst_frames, burst_fps, capture_fps, shoot)
	# A one-frame full-screen flash (a stray camera, an unlit level for a frame) is a defect the gate fails on, not a judge's call.
	var flash := Array(Burst.flashes(lumas))
	var line := {"item": item, "clip": clip, "press": i, "action": String(_pressed[0]), "frames": r.frames, "saved": saved[0], "flash": flash,
		"want": burst_frames, "fps": burst_fps, "span": snappedf(r.span, 0.001), "physics_span": snappedf(r.physics_span, 0.001),
		"gap_min": snappedf(r.gap_min, 0.0001), "gap_max": snappedf(r.gap_max, 0.0001), "scale": snappedf(r.scale, 0.0001),
		"capture_fps": capture_fps, "dir": sub.get_file()}
	var f := FileAccess.open("%s/burst.json" % sub, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(line))
	print("REALMATCH_BURST " + JSON.stringify(line))
	return true


## Turns the player away from a wall nearer than CLEAR_AHEAD (times the body scale) in front of him, with the analogue look actions, until
## he faces open ground (a bounded wait of CLEAR_WAIT; a start already clear returns at once). A spawn flush against a wall pressed the
## muzzle into it for the first frames (lmg D6).
func _clear_start(me: Node) -> void:
	var body := me as Node3D
	if body == null or not InputMap.has_action(&"gs_fps_look_left"):
		return
	var sc := _body_scale()
	var waited := 0.0
	while waited < CLEAR_WAIT:
		var space := body.get_world_3d().direct_space_state
		var from := body.global_position + Vector3(0.0, 1.1 * sc, 0.0)
		var forward := Placement.facing(_view_yaw(body))
		var need := Placement.CLEAR_AHEAD * sc
		var rids := Placement.body_rids(body)
		if Placement.clear_ahead(space, from, forward, need, rids):
			break
		var want := Placement.open_heading(space, from, forward, need, rids)
		var turn := Route.turn_angle(forward, want)
		var strength := clampf(absf(turn) / FULL_TURN, 0.15, 1.0)
		_look(&"gs_fps_look_left", strength if turn > 0.0 else 0.0)
		_look(&"gs_fps_look_right", strength if turn < 0.0 else 0.0)
		await _seconds(0.1)
		waited += 0.1
	_look(&"gs_fps_look_left", 0.0)
	_look(&"gs_fps_look_right", 0.0)


## Waits (bounded by [param limit]) until the first-person view is lit and still: its mean colour agrees across SETTLE_SAMPLES samples 0.25 s
## apart (auto exposure, the sky and the reflection probes ready; the first frame had a blue-violet cast across all three cameras, lmg D7).
## True when it settled, or at once on a renderer that draws nothing (headless).
func _settle(limit: float) -> bool:
	if DisplayServer.get_name() == "headless":
		return true
	var history: Array[Color] = []
	var waited := 0.0
	while waited < limit:
		await RenderingServer.frame_post_draw
		history.append(Placement.mean_color(root.get_texture().get_image()))
		if Placement.settled(history):
			return true
		await _seconds(0.25)
		waited += 0.25
	return false


func _until_ready(limit: float) -> bool:
	var waited := 0.0
	while waited < limit:
		if _ready_to_film():
			return true
		await _seconds(0.25)
		waited += 0.25
	return false


## Saves [param view]'s frame as <dir>/<tag>_NNN.jpg and keeps the image in [member _saved_image] (null when the view has
## none). Returns nothing: games override it with that signature (FC's tools/real_match.gd), and a changed one is a parse error.
func _save(dir: String, tag: String, i: int, view: Viewport) -> void:
	var img: Image = view.get_texture().get_image()
	_saved_image = img
	var path := "%s/%s_%03d.jpg" % [dir, tag, i]
	if img == null or img.save_jpg(path, 0.9) != OK:
		errors += 1
		printerr("%s: cannot save %s" % [_tag(), path])


## How big the player's body is next to a person: the behind-right and opponent cameras stand this many times further out. A game
## whose player is a truck or a plane returns its size (about 4.0) so the cameras sit outside it.
func _body_scale() -> float:
	return 1.0


func _place_outside(me: Node) -> void:
	var body := me as Node3D
	var sc := _body_scale()
	var feet := body.global_position
	var yaw := _view_yaw(body) if is_nan(_frame_yaw) else _frame_yaw
	var turn := Basis(Vector3.UP, yaw)
	var target := feet + Vector3(0.0, 1.1 * sc, 0.0)
	# A teleport (a fall into the kill plane, a respawn) is a cut, not a flight across the map: the cameras start over.
	if Placement.teleported(_last_target, target, TELEPORT * sc):
		_forget_cameras()
		_forget_route()
	_last_target = target
	# Behind-right on a spring arm, last frame's behind side first (no swapping sides every frame), then the other side, then above and
	# in front when the map, another player or a tree is in the way. Only a behind side is remembered: a front spot used once past a tree
	# must not hold the camera in front for the rest of the clip.
	var order: Array[int] = [_spot, 1 - _spot, 2, 3, 4]
	var spots: Array[Vector3] = []
	for k in order:
		spots.append(feet + turn * (BEHIND_SPOTS[k] * sc))
	# A behind side the arm only pulls in (a doorway, a corridor) is kept, as a game's own spring arm does: hopping to above-behind for the
	# frame the player passes a door frame reads as a camera pop.
	var pick: Dictionary = Placement.choose(body, target, spots.slice(0, 2), 1.2 * sc, _behind_off)
	if not bool(pick.clear):
		pick = Placement.choose(body, target, spots, 1.2 * sc, _behind_off)
	if float(pick.length) < INSIDE * sc:
		pick = Placement.widest(body, target, 3.0 * sc, 0.4 * sc)
	elif order[int(pick.index)] < 2:
		_spot = order[int(pick.index)]
	var behind_at: Vector3 = Placement.glide(body, target, _behind_off, pick.at, sc)
	behind_at = Placement.refine(body, target, _behind_off, behind_at, spots, sc)
	_behind_off = behind_at - target
	_aim(behind_camera, behind_at, target)
	# The opponent stands in front of the player, at eye height, looking back at him: the front hemisphere only (Placement.front_spots: far
	# to near, swung up to 70 degrees aside, never behind or overhead), so a wall ahead shortens the spot instead of sending it round him.
	var opp: Dictionary = Placement.front_pick(body, target, feet, yaw, sc, _opponent_off, OPPONENT_KEEP)
	var prev_opp := _opponent_off if Placement.in_front(_opponent_off, yaw) else Vector3.INF
	var opp_at: Vector3 = Placement.glide(body, target, prev_opp, opp.at, sc)
	if not Placement.in_front(opp_at - target, yaw):
		opp_at = opp.at
	opp_at = Placement.refine(body, target, prev_opp, opp_at, Placement.front_spots(feet, yaw, sc), sc)
	_opponent_off = opp_at - target
	_aim(opponent_camera, opp_at, target, Placement.facing(yaw) * 0.6 + Vector3(0.0, 0.2, 0.0))
	opponent_camera.far = 400.0
	var at := poi if poi_name.is_empty() else _poi_of(poi_name)
	if at != Vector3.INF:
		opponent_camera.global_position = at + Vector3(4.0, 2.5, 5.0)
		opponent_camera.look_at(at + Vector3(0.0, 0.8, 0.0))
		opponent_camera.far = 400.0


## Forgets last frame's camera offsets and the chosen sides: the next frame places both cameras fresh.
func _forget_cameras() -> void:
	_behind_off = Vector3.INF
	_opponent_off = Vector3.INF
	_last_target = Vector3.INF
	_spot = 0


## After a teleport the route's waypoint and stuck timer belong to the old place: starts a new one and lets go of the held keys so the
## player does not walk the old heading off the spawn.
func _forget_route() -> void:
	_route = Route.new()
	_release_inputs()


## The way the player looks, as a yaw about +Y: the window's camera, since many controllers turn a head pivot and leave the body's own yaw
## at zero (behind-right then stood in front of the player); the body's yaw when there is no camera or it looks straight down.
func _view_yaw(body: Node3D) -> float:
	var cam := root.get_camera_3d()
	if cam != null:
		var f := -cam.global_basis.z
		if Vector2(f.x, f.z).length_squared() > 1e-4:
			return atan2(-f.x, -f.z)
	return float(body.global_rotation.y)


## Stands [param cam] at [param at] looking at [param target]; a spot pulled all the way in looks from just above-behind instead (look_at
## refuses a zero or vertical direction).
func _aim(cam: Camera3D, at: Vector3, target: Vector3, close := Vector3(0.0, 0.3, 0.4)) -> void:
	var dir := target - at
	if dir.length() < 0.3 or absf(dir.normalized().y) > 0.98:
		at = target + close
	cam.global_position = at
	cam.look_at(target)


## The world position of the prop named [param spec] ("lib/dm_carsedan", "dm_carsedan#2"): the centre of the Nth visible node in the
## loaded world whose name matches, or INF (with an error naming the candidates) when none does.
func _poi_of(spec: String) -> Vector3:
	var want := spec
	var nth := 0
	if "#" in spec:
		want = spec.get_slice("#", 0)
		nth = spec.get_slice("#", 1).to_int()
	want = want.get_file().get_basename().to_lower()
	var found: Array[Vector3] = []
	var seen: PackedStringArray = []
	for node: Node in root.find_children("*", "Node3D", true, false):
		var n3 := node as Node3D
		var key := String(n3.name).to_lower()
		if key.contains(want) and n3.is_visible_in_tree():
			# The outermost match only: a model's own child nodes carry its name too.
			if n3.get_parent() != null and String(n3.get_parent().name).to_lower().contains(want):
				continue
			var bounds := _node_bounds(n3)
			found.append(n3.global_transform * bounds.get_center() if bounds.size != Vector3.ZERO else n3.global_position)
		elif n3.get_parent() != null and String(n3.get_parent().name).to_lower() == "props" and seen.size() < 12:
			seen.append(String(n3.name))
	if nth < found.size():
		print("%s: poi %s -> %d matches, using #%d at %s" % [_tag(), spec, found.size(), nth, found[nth]])
		return found[nth]
	errors += 1
	printerr("%s: poi '%s' matched %d nodes (wanted #%d); props nodes seen: %s" % [_tag(), spec, found.size(), nth, seen])
	return Vector3.INF


## [param n]'s meshes' bounds in its own space.
func _node_bounds(n: Node3D) -> AABB:
	var box := AABB()
	var first := true
	for m: Node in n.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if mi.mesh == null:
			continue
		var b := (n.global_transform.affine_inverse() * mi.global_transform) * mi.get_aabb()
		box = b if first else box.merge(b)
		first = false
	return box


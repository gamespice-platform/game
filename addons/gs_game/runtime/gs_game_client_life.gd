extends RefCounted

## [GSGameClient]'s gate, stepped setup, touch buttons, pointer holds and teardown; the client keeps the state and the overridable seams. No class_name: the client preloads it.

const _Profiler := preload("res://addons/gs_game/runtime/gs_game_profiler.gd")


static func wire_gate(c: Node) -> void:
	c.gate = c._make_gate()
	if c.gate == null:
		return
	c.gate.opened.connect(c._refresh_blocked)
	c.gate.closed.connect(c._refresh_blocked)
	if c.report_loading:
		c.gate.opened.connect(c._on_gate_cover.bind(false))
		c.gate.closed.connect(c._on_gate_cover.bind(true))
	if c.arm_shader_group:
		arm_shader_group(c)


## Arms Forward+'s lightmap shader group under the loading cover with GameSpice Core's [GSShaderGroupArm], before the
## level's shaders exist: the renderer otherwise enables it at the level's first lightmapped draw and compiles it for
## every live shader in that frame (~1000 ms on FC's dm_box, 9 ms armed). Once per run; nothing headless or off
## Forward+. Launch value `cl_shader_group_arm 0` leaves it to the first lightmapped frame, as before.
static func arm_shader_group(c: Node) -> GSShaderGroupArm:
	if _armed or GSLoadBudget.launch_value("cl_shader_group_arm") == "0":
		return null
	var arm := GSShaderGroupArm.start(c)
	if arm != null:
		_armed = true
		arm.armed.connect(func() -> void: GSLog.info(c.CHANNEL, "shader group armed"))
	return arm


static var _armed: bool = false


## A drawing client's boot work under the cover: the profiler's and the movement sounds' scripts compile on a loader thread
## from here, so setup's pieces find them ready rather than waiting frames, and [GSGameShaderWarm] compiles the world's shaders
## when [member GSGameClient.use_world_shader_warm] is on. Nothing headless or [member GSGameClient.gate_only].
static func warm_boot(c: Node) -> void:
	if c.gate_only or DisplayServer.get_name() == "headless":
		return
	if c.use_profiler:
		var _loading := _Profiler.request_script()
	if c.use_slide_sounds or c.use_landing:
		GSGameClientExtras.request_audio_scripts()
	if c.use_world_shader_warm:
		GSGameShaderWarm.start(c, c.gate)


static func make_gate(c: Node) -> GSLoadGate:
	var made := GSLoadGate.new()
	made.require_camera = c.require_camera
	made.warm_up_on_open = c.warm_up and DisplayServer.get_name() != "headless"
	if c.cover != null:
		made.cover = c.cover
	elif c.cover_scene != null:
		made.cover_scene = c.cover_scene
	if c.spawned_fn.is_valid():
		made.require(c.REASON_SPAWNED, c.spawned_fn, c.spawned_text)
	# Content downloads and quota errors show a bottom-right bar even when a shell skips its cover (gs-core with GSBusyIndicator).
	if &"content_service" in made:
		made.content_service = &"gs_cloud_client"
	# Under the host: the gate marks its parent for GSLoadGate.of. A host still readying refuses a child, so wait a frame.
	if c.host.is_node_ready():
		c.host.add_child(made)
	else:
		c.host.add_child.call_deferred(made)
	return made


static func stepped(c: Node, between: Callable) -> GSResult:
	var pieces: Array[StringName] = c._setup_pieces()
	var stepping := between.is_valid() or (DisplayServer.get_name() != "headless" and c.is_inside_tree())
	# GameSpice Profiler is the costly piece: its script compiles on a loader thread (from _ready) while the pieces before it run.
	var profiler_loading: bool = stepping and c.use_profiler and c.is_inside_tree() and &"profiler" in pieces and _Profiler.request_script()
	var profiler_script: Resource = null
	for i in pieces.size():
		if pieces[i] == &"profiler" and profiler_loading:
			# With between, every frame boundary is the game's (it may hold the multiplayer poll across them): never end one here.
			profiler_script = await _Profiler.await_script(c.get_tree(), between.is_valid())
			GSLog.debug(c.CHANNEL, "profiler script loaded off the main thread", {"ok": profiler_script != null})
		c._run_setup_piece(pieces[i])
		if i == pieces.size() - 1:
			break
		if between.is_valid():
			await between.call(pieces[i])
		elif DisplayServer.get_name() != "headless" and c.is_inside_tree():
			await c.get_tree().process_frame
	return c._finish_setup()


static func run_piece(c: Node, piece: StringName) -> void:
	var started := Time.get_ticks_usec()
	match piece:
		&"chat":
			GSGameClientExtras.wire_chat(c)
			c._wire_pointer_modals()
		&"settings":
			if c.use_settings and c.menu == null:
				c._build_settings()
		&"console":
			if c.use_console:
				c.add_console()
		&"profiler":
			GSGameClientExtras.add_profiler(c)
		&"menu":
			c._wire_menu()
		&"look":
			GSGameClientLook.build(c)
		&"sounds":
			GSGameClientExtras.collect_audio_scripts(c)
			GSGameClientExtras.add_slide_sounds(c)
		&"landing":
			GSGameClientExtras.add_landing(c)
		&"quality":
			GSGameClientExtras.add_render_quality(c)
			GSGameClientExtras.watch_latency_net(c)
	c.setup_usec[piece] = Time.get_ticks_usec() - started


static func unwire_chat(c: Node) -> void:
	if c.chat == null or not is_instance_valid(c.chat):
		return
	for signal_name: StringName in [&"typing_changed", &"opened", &"closed"]:
		if c.chat.has_signal(signal_name) and c.chat.is_connected(signal_name, c._refresh_blocked):
			c.chat.disconnect(signal_name, c._refresh_blocked)


static func chat_typing(chat: Node) -> bool:
	if chat == null or not is_instance_valid(chat):
		return false
	if chat.has_method(&"is_typing"):
		return bool(chat.call(&"is_typing"))
	if chat.has_method(&"is_open"):
		return bool(chat.call(&"is_open"))
	return false


static func touch_board(c: Node, down: bool) -> void:
	var board_node: Object = c.board
	if board_node == null or not is_instance_valid(board_node):
		return
	if not down:
		board_node.call(&"close")
	elif not c.is_menu_open() and not c._chat_typing() and not c.is_input_blocked():
		board_node.call(&"open")


static func touch_maps(c: Node) -> bool:
	var maps: Object = c.maps
	if maps == null or not is_instance_valid(maps) or c.is_input_blocked() or c.is_menu_open():
		return false
	if &"enabled" in maps and not bool(maps.get(&"enabled")):
		return false
	maps.call(&"open")
	return true


static func hold_pointer(c: Node, key: Variant) -> void:
	c._pointer_holds[key] = true
	if c.capture_pointer and c._set_up and not c.gate_only:
		c._free_pointer()
	c._refresh_blocked()


static func release_pointer(c: Node, key: Variant) -> void:
	if not c._pointer_holds.erase(key):
		return
	c._refresh_blocked()
	if c.capture_pointer and c._set_up and not c.gate_only and not GSPlatform.is_web() \
			and not c.is_menu_open() and not c._chat_typing() and not c._busy() and c._pointer_wanted():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


static func hit_flinch(sampler_fn: Callable, camera_fn: Callable, aim_fn: Callable, tunables_fn: Callable) -> GSGameHitFlinch:
	var made := GSGameHitFlinch.new()
	made.sampler_fn = sampler_fn
	made.camera_fn = camera_fn
	made.aim_fn = aim_fn
	made.tunables_fn = tunables_fn
	return made


static func exit_tree(c: Node) -> void:
	c.restore_map_config()
	GSGameClientExtras.disconnect_registry_bus(c)
	if c.user_tier_on:
		# Process-wide flag: left on, it would hand the next server's addons the player's files.
		c.user_tier_on = false
		GSAddonConfig.set_user_tier(false)
	GSGamePageGuard.clear(c, false)
	if c.screen_fit != null:
		c.screen_fit.detach(true)

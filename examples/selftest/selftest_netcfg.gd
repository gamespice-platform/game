extends "selftest_hooks.gd"

## The net-ceiling, snapshot-rate, npc-lod, services and map-content sections of game_selftest.gd.

func _caps(game_values: Dictionary, ceiling: Dictionary, tick := 64) -> GSNetConfig:
	var c := GSNetConfig.new()
	c.tick_rate = tick
	for key in game_values:
		c.set(key, game_values[key])
	GSGameNetcode.cap(c, ceiling)
	return c


func _test_cpu_usec() -> void:
	_section("GSGameCheckSuite.cpu_usec counts CPU time, not wall time")
	var a := GSGameCheckSuite.cpu_usec()
	var w0 := Time.get_ticks_usec()
	var x := 0
	while Time.get_ticks_usec() - w0 < 30000:
		x += 1
	var burned := GSGameCheckSuite.cpu_usec() - a
	_check(burned >= 15000 and burned < 200000, "a 30 ms spin reads as about 30 ms", "%d us" % burned)
	var b := GSGameCheckSuite.cpu_usec()
	OS.delay_msec(60)
	var slept := GSGameCheckSuite.cpu_usec() - b
	_check(slept < 30000 or not GSGameCheckSuite.cpu_is_real(), "a 60 ms sleep costs no CPU (wall fallback excused)", "%d us" % slept)
	_done()


func _test_operator_net_ceiling() -> void:
	_section("an operator's net limits are a ceiling on the game's own")

	var c := _caps({"per_client_budget": 500000}, {"per_client_budget": 1000000})
	_check(c.per_client_budget == 500000, "a game value under the cap is kept")
	c = _caps({"per_client_budget": 2000000}, {"per_client_budget": 1000000})
	_check(c.per_client_budget == 1000000, "a game value over the cap is clamped")
	c = _caps({"per_client_budget": 0}, {"per_client_budget": 1000000})
	_check(c.per_client_budget == 1000000, "a game that is unlimited takes the operator's cap")
	c = _caps({"per_client_budget": 2000000}, {"per_client_budget": 0})
	_check(c.per_client_budget == 2000000, "an operator 0 leaves the game's value alone")
	c = _caps({"per_client_budget": 0}, {"per_client_budget": 0})
	_check(c.per_client_budget == 0, "0 on both sides stays unlimited")
	c = _caps({"per_client_packet_rate": 60}, {"per_client_packet_rate": 30})
	_check(c.per_client_packet_rate == 30, "the packet rate is clamped the same way")
	c = _caps({"max_entities_per_snapshot": 256}, {"max_entities_per_snapshot": 64})
	_check(c.max_entities_per_snapshot == 64, "so is the entity cap")
	c = _caps({"mtu": 1200}, {"mtu": 1000})
	_check(c.mtu == 1000, "and the mtu")
	c = _caps({"interpolation_buffer": 2.0}, {"interpolation_buffer": 3.0})
	_check(is_equal_approx(c.interpolation_buffer, 3.0), "the interpolation buffer is overridden, not capped")

	c = _caps({"interest_radius": 300.0}, {"interest_radius": 150.0})
	_check(is_equal_approx(c.interest_radius, 150.0), "the relevance radius is clamped to the operator's metres")
	c = _caps({"interest_radius": 100.0}, {"interest_radius": 150.0})
	_check(is_equal_approx(c.interest_radius, 100.0), "a game radius under the cap is kept")
	c = _caps({"interest_radius": 300.0}, {"interest_radius": 0.0})
	_check(is_equal_approx(c.interest_radius, 300.0), "an operator radius of 0 leaves the game's")
	c = _caps({"far_every": 1, "far_distance": 0.0}, {"far_every": 4, "far_distance": 60.0})
	_check(c.far_every == 4 and is_equal_approx(c.far_distance, 60.0), "far_every and far_distance are the operator's to set")

	c = _caps({}, {"stagger_snapshots": 1})
	_check(c.stagger_snapshots, "stagger_snapshots is the operator's to turn on")
	c = _caps({}, {})
	_check(not c.stagger_snapshots, "and stays off without it")

	c = _caps({"snapshot_rate": 32}, {"snapshot_rate": 66})
	_check(c.snapshot_rate == 32, "a snapshot cap above the game's rate changes nothing")
	c = _caps({"snapshot_rate": 32}, {"snapshot_rate": 20})
	_check(c.snapshot_rate == 16, "a snapshot cap of 20 on tick 64 lands on the divisor 16")
	c = _caps({"snapshot_rate": 30}, {"snapshot_rate": 66}, 30)
	_check(c.snapshot_rate == 30, "and never above the tick rate")
	c = _caps({"snapshot_rate": 32}, {"snapshot_rate": 0})
	_check(c.snapshot_rate == 32, "a snapshot cap of 0 uses the game's rate")
	c = _caps({"snapshot_rate": 32}, {})
	_check(c.snapshot_rate == 32 and GSGameNetcode.cap(c, {}).is_empty(), "no ceiling changes nothing, and logs nothing")
	_done()


func _test_snapshot_rate_adapts_to_slots() -> void:
	_section("the snapshot rate follows the server's size: kept to 32 slots, lower past it, never raised")
	var c := GSNetConfig.new()
	c.tick_rate = 64
	c.snapshot_rate = 30
	_check(GSGameNetcode.adapt_snapshot_rate(c, 32) == "" and c.snapshot_rate == 30, "32 slots keep the game's rate")
	_check(GSGameNetcode.adapt_snapshot_rate(c, 64) != "" and c.snapshot_rate == 16, "64 slots: 20 lands on the divisor 16")
	_check(c.stagger_snapshots, "and the peers are staggered over the ticks between snapshots")
	c.snapshot_rate = 30
	_check(GSGameNetcode.adapt_snapshot_rate(c, 100) != "" and c.snapshot_rate == 16, "100 slots: 16")
	_check(GSGameNetcode.adapt_snapshot_rate(c, 100) == "", "and a second call changes nothing")
	c.snapshot_rate = 8
	_check(GSGameNetcode.adapt_snapshot_rate(c, 100) == "" and c.snapshot_rate == 8, "a lower game rate is never raised")
	c.tick_rate = 60
	c.snapshot_rate = 30
	var _l := GSGameNetcode.adapt_snapshot_rate(c, 200)
	_check(c.snapshot_rate == 10, "200 slots on tick 60: 10")
	_check(GSGameNetcode.adapt_snapshot_rate(null, 100) == "", "no config is a no-op")
	_done()


class FakeNpcLimits:
	extends RefCounted
	var sense_quiet_mult := 1


class FakeNpcSpawner:
	extends Node
	var sense_workers := 0
	var limits := FakeNpcLimits.new()


func _test_npc_lod_cvars() -> void:
	_section("GSGameNpcLod: the cvars exist, default off, and reach the spawner")

	var console := GSConsole.new()
	add_child(console)
	GSGameNpcLod.ensure_cvars(console)
	GSGameNpcLod.ensure_cvars(console)
	var all := true
	for name: String in GSGameNpcLod.CVARS:
		all = all and console.find_cvar(name) != null
	_check(all, "every cvar is registered, twice over without harm")
	_check(console.get_int("npc_lod") == 0 and console.get_int("npc_sense_quiet") == 1, "and each defaults to off")

	var spawner := FakeNpcSpawner.new()
	add_child(spawner)
	var sc := GSServerConfig.new()
	sc.threads_npc = true
	sc.worker_threads = 3
	var lod := GSGameNpcLod.attach(self, console, spawner, sc)
	_check(lod != null and spawner.sense_workers == sc.npc_workers(), "attach hands the sense workers sv_threads_npc gives (%d)" % spawner.sense_workers)
	_check(spawner.limits.sense_quiet_mult == 1 and lod.scheduler == null, "with the cvars at rest nothing changes and no scheduler is built")

	console.set_cvar("npc_sense_quiet", "3")
	lod.follow(0.016)
	_check(spawner.limits.sense_quiet_mult == 3, "npc_sense_quiet is followed live")

	console.set_cvar("npc_lod", "1")
	lod.follow(0.016)
	var have_ai := ResourceLoader.exists(GSGameNpcLod.SCHEDULER_SCRIPT)
	_check((lod.scheduler != null) == have_ai, "npc_lod builds the scheduler when gs-npc-ai is present (%s)" % str(have_ai))
	_check(not have_ai or lod.scheduler.config.enabled, "and enables it")
	lod.release()
	spawner.queue_free()
	console.queue_free()
	_done()


func _test_operator_ceiling_reaches_the_netcode() -> void:
	_section("the module applies the server's ceiling before the netcode starts")

	_server.set_meta(GSGameNetcode.CEILING_META, {"snapshot_rate": 12, "max_entities_per_snapshot": 8})
	var loaded: GSResult = await _load_module()
	_server.remove_meta(GSGameNetcode.CEILING_META)

	if not _check(loaded.ok, "the module loads", str(loaded.error)):
		_done()
		return

	var module := loaded.value as GSGameModule
	_check(module.net != null and module.net.config.snapshot_rate == 12, "the snapshot rate is the operator's (12 divides tick 60)")
	_check(module.net != null and module.net.config.max_entities_per_snapshot == 8, "and the entity cap")
	_unload_module()
	_done()


class _AskedModeration extends Node:
	var asked: Array[String] = []

	func check_admission(uid: String, _address: String) -> GSResult:
		asked.append(uid)
		return GSResult.success(null)


## [GSGameServices] in a project that has none of the three addons it drives.
##
## Skipping must be quiet and complete: setup succeeds, admission passes, the fan-out is a no-op, and a line is refused in a way a caller can act on. Chat routing proper is asserted in a game that has the addons.
func _test_services_without_the_addons() -> void:
	_section("the services layer, in a build with none of its addons")

	var services := GSGameServices.new()
	services.name = "Services"
	add_child(services)

	var ready_now: GSResult = await services.setup(_server, _game, null)

	_check(ready_now.ok, "it sets up", str(ready_now.error) if not ready_now.ok else "")
	_check(services.chat == null, "and builds no chat, because there is none to build")
	_check(services.voice == null or ResourceLoader.exists("res://addons/gs_voice/runtime/gs_voice_manager.gd"), "no voice unless gs-voice is linked")
	_check(services.moderation == null or ResourceLoader.exists(GSGameServices.MODERATION_SCRIPT), "and no moderation unless gs-moderation is linked")

	_check(
		services.check_admission(_fake_session(9, 9, "Ada")).ok,
		"admission passes when there is no moderation to ask"
	)
	var held := services.moderation
	var stub := _AskedModeration.new()
	services.moderation = stub
	services.check_admission(_who(2, "backbone:ann"))
	services.moderation = held
	_check(stub.asked == ["backbone:ann"], "a ban is looked up by account, never by seat number", str(stub.asked))
	stub.free()

	# The fan-out a module calls on every join and leave. With no layers at all these are
	# the calls that would crash a server that installed nothing.
	services.add_peer(9)
	services.remove_peer(9)
	services.relay_voice(9, PackedByteArray([1, 2, 3]))
	_check(true, "the peer fan-out and a voice frame are no-ops rather than crashes")

	var said := services.say(9, &"all", "hello")
	_check(
		not said.ok and said.error.code == GSError.CODE_UNSUPPORTED,
		"and a line is refused as unsupported rather than silently dropped",
		str(said.error.code)
	)

	var lines := services.describe_lines()
	var mentions_relay := false

	for line in lines:
		if line.findn("relay") >= 0:
			mentions_relay = true

	_check(mentions_relay, "describe_lines says whether the website relay is on")

	services.queue_free()
	_done()


class _FakeGames extends RefCounted:
	var maps := PackedStringArray()
	var server_deps := PackedStringArray()
	func current_maps() -> PackedStringArray: return maps
	func current_server_dependencies() -> PackedStringArray: return server_deps


class _FakeServer extends RefCounted:
	var games: Object = null


class _FakeManager extends RefCounted:
	var games: Array = []


## What GameSpice Cloud's auto-update is told to watch, and that a build without GameSpice Cloud gets none.
func _test_auto_update_wiring() -> void:
	_section("server auto-update wiring")
	var delivered := GSGameDescriptor.new()
	delivered.game_id = "fc"
	delivered.content_id = "me/fc"
	delivered.version = "0.1.0"
	delivered.scene = "scenes/main.tscn"
	delivered.dependencies = PackedStringArray(["me/lib@1.0.0"])
	delivered.maps = PackedStringArray(["me/dm_one@2"])
	var built_in := GSGameDescriptor.new()
	built_in.game_id = "local"
	built_in.scene = "res://examples/fixtures/none.tscn"
	var manager := _FakeManager.new()
	manager.games = [delivered, built_in]
	var fake := _FakeServer.new()
	fake.games = manager
	var watched := GSGameModule.watched_packs(fake)
	_check(watched == [
		{"id": "me/fc", "version": "0.1.0"},
		{"id": "me/lib", "version": "1.0.0"},
		{"id": "me/dm_one", "version": "2"},
	], "a delivered game's own pack, dependencies and maps; a built-in game adds nothing", str(watched))
	_check(GSGameModule.watched_packs(null).is_empty(), "no server watches nothing")
	_check(
		GSGameModule.start_auto_update(_server) == null or ResourceLoader.exists(GSGameModule.AUTO_UPDATE_SCRIPT),
		"a build without gs-cloud starts no updater"
	)
	_done()


## The profiler placement is optional: with GameSpice Profiler absent it places nothing and parses.
func _test_profiler_placement() -> void:
	_section("profiler placement")
	var prof := preload("res://addons/gs_game/runtime/gs_game_profiler.gd")
	var host := Node.new()
	add_child(host)
	var placed: Node = prof.add(host)
	if ResourceLoader.exists(prof.SCRIPT):
		_check(placed != null and GSRegistry.get_service(&"gs_profiler") == placed, "placed and registered as gs_profiler")
		_check(prof.add(host) == null, "placing twice adds nothing")
		var cfg: Variant = placed.get(&"config")
		_check(cfg is Object and str((cfg as Object).get(&"perf_game_id")) != "", "the placed profiler knows the game id for its perf reports")
		prof.set_map(placed, "dust")
		prof.net_cost(&"selftest", 1, 10)
		prof.signal_emitted(host, &"ready")
	else:
		_check(placed == null and host.get_child_count() == 0, "a build without gs-profiler places nothing")
	prof.install_server(null)
	prof.net_cost(&"selftest", 0, 10)
	prof.set_map(null, "x")
	_check(prof.perf_game_id() != "", "a game id is always derived (setting, repo directory or project name)")
	host.queue_free()
	await _late_console_after_free()
	_done()


## The registry outlives a client: a late console registration for a freed client must find nothing, not a freed capture.
func _late_console_after_free() -> void:
	var c := GSGameClient.new()
	var id := c.get_instance_id()
	c.free()
	GSGameClientExtras._bind_if_alive(id)
	_check(instance_from_id(id) == null, "a profiler hook for a freed client resolves to nothing and raises no error")
	var live := GSGameClient.new()
	add_child(live)
	_check(not GSGameClientExtras.bind_profiler_console(live), "a live client with no profiler binds nothing")
	live.queue_free()


## GSGameContent, against a stand-in manager: the keys a server names, where each mounts,
## and the directories a game is handed. No content client here, so a pack that is not on
## the disk is a warning and is left out, which is the path a build without GameSpice Cloud takes.
func _test_map_content() -> void:
	_section("the map packs a server names (GSGameContent)")

	var games := _FakeGames.new()
	games.maps = PackedStringArray(["me/course_a@1.0.0", "me/shared@2"])
	games.server_deps = PackedStringArray(["me/shared@2", "me/old_maps@0.1.0"])
	var fake := _FakeServer.new()
	fake.games = games

	_check(GSGameContent.map_keys(fake) == PackedStringArray(["me/course_a@1.0.0", "me/shared@2", "me/old_maps@0.1.0"]),
		"the maps first, then the server-only packs, each once", str(GSGameContent.map_keys(fake)))
	_check(GSGameContent.map_keys(fake, false) == games.maps, "and without the server-only packs when asked")
	_check(GSGameContent.map_keys(null).is_empty() and GSGameContent.map_keys(_FakeServer.new()).is_empty(),
		"no server, or one without a manager, names nothing")
	_check(GSGameContent.mount_of("me/course_a@1.0.0") == "res://gs_cloud/me/course_a/1.0.0",
		"a key mounts where gs-cloud mounts it")

	var old_root := "res://dot_cloud/me/course_old/1.0.0"
	DirAccess.make_dir_recursive_absolute(old_root)
	_check(GSGameContent.mount_of("me/course_old@1.0.0") == old_root, "a pack signed before the rename is found where it mounted")
	GSPaths.remove_tree("res://dot_cloud")

	# One pack "already mounted" on the disk; the others are not and there is no client.
	var root := "res://gs_cloud/me/course_a/1.0.0/courses"
	DirAccess.make_dir_recursive_absolute(root)
	var dirs: PackedStringArray = await GSGameContent.map_dirs(fake, "courses")
	_check(dirs == PackedStringArray([root]), "a mounted pack's subdirectory is handed over, the rest left out", str(dirs))
	var missing: GSResult = await GSGameContent.ensure_one("me/shared@2")
	_check(not missing.ok and missing.error.code == GSError.CODE_STATE,
		"and with no content client a fetch fails with the reason, not a crash")
	for d in ["res://gs_cloud/me/course_a/1.0.0/courses", "res://gs_cloud/me/course_a/1.0.0",
			"res://gs_cloud/me/course_a", "res://gs_cloud/me", "res://gs_cloud"]:
		DirAccess.remove_absolute(d)
	_done()


class _PointsRoster:
	extends RefCounted
	var joined: Array[int] = [4, 5]

	func session_of(userid: int) -> int:
		return userid * 10


class _PointsModule:
	extends Node
	var roster := _PointsRoster.new()
	var server: Object = null
	var filed: Array = []

	func report_points(session: Variant, event_key: String, count: int = 1, meta: Dictionary = {}) -> void:
		filed.append([session, event_key, count, meta])


## The round-end points and site skins every game wrote for itself.
func _test_shared_points_and_skins() -> void:
	_section("shared round points and site skins")
	var points := preload("res://addons/gs_game/runtime/gs_game_points.gd")
	var module := _PointsModule.new()
	var match_node := Node.new()
	match_node.add_user_signal("round_ended")
	points.wire_rounds(module, match_node)
	match_node.emit_signal(&"round_ended", 1, 0, 1)
	_check(module.filed.size() == 2 and module.filed[0] == [40, "round_played", 1, {"humans": 2}],
			"a finished round files one round_played per seated player", str(module.filed))
	module.filed.clear()
	var abandoned: int = points._abandoned()
	match_node.emit_signal(&"round_ended", 2, 0, abandoned)
	_check((abandoned >= 0 and module.filed.is_empty()) or not ResourceLoader.exists(points.MATCH_RULES_PATH),
			"an abandoned round pays nobody")
	points.report_userid(module, 4, "x_achievement")
	_check(module.filed.filter(func(f: Array) -> bool: return f[1] == "x_achievement").is_empty(),
			"no server, so nobody to file an achievement for")
	var skins := preload("res://addons/gs_game/runtime/gs_game_site_skins.gd")
	_check(skins.atlases("res://t/")[6] == "res://t/texture-d.png", "atlases follow the skin order")
	_check(skins.stock_index(&"u7") == int(hash("u7") & 0x7fffffff) % 6, "the stock choice is the games' old hash")
	if GSGameAvatarContent.available():
		var schema: Resource = skins.schema(&"t_people")
		_check(schema.get(&"parts").size() == 18 and schema.get(&"slots")[0].get(&"default_part") == &"skin_a",
				"the schema has every skin and one required slot")
		var site: Resource = (load(skins.AVATAR_PATH) as GDScript).call(&"make", &"builtin")
		site.call(&"set_part", &"top", &"top.skin-k")
		var worn: Resource = skins.from_site(site, &"t_people")
		_check(worn != null and skins.skin_index(worn, &"t_people") == 5, "a site top is worn as that person")
		site.call(&"set_part", &"top", &"top.skin-z")
		_check(skins.from_site(site, &"t_people") == null and skins.skin_index(worn, &"other") == -1,
				"a skin the kit lacks or another schema is nobody's")
	match_node.free()
	module.free()
	_done()


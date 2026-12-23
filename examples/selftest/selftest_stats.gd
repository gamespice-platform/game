extends "selftest_slide.gd"

## The stats feed and the key a player's numbers are filed under.

const KEY_A := "user://selftest_stats_a.key"
const KEY_B := "user://selftest_stats_b.key"


class _FakeIdentity extends RefCounted:
	var uid := ""
	var is_guest := false
	var claims: Dictionary = {}
	func _init(p_uid: String, guest: bool = false, p_claims: Dictionary = {}) -> void:
		uid = p_uid
		is_guest = guest
		claims = p_claims


class _FakePlatformPlayer extends RefCounted:
	var k := ""
	func key() -> String: return k


func _fake_session(peer_id: int, userid: int, who: String) -> GSClientSession:
	var session := GSClientSession.new()
	session.peer_id = peer_id
	session.userid = userid
	session.display_name = who
	return session


func _who(userid: int, uid: String, guest: bool = false, claims: Dictionary = {}) -> GSClientSession:
	var s := _fake_session(userid + 100, userid, uid)
	s.identity = _FakeIdentity.new(uid, guest, claims)
	return s


func _feed_on(file: String) -> GSGameStatsFeed:
	var f := GSGameStatsFeed.new()
	f.scope_key_file = file
	return f


class _FakeTracker extends RefCounted:
	var begun: Array = []
	var ended: Array = []
	func begin(id: StringName, who: String = "", meta: Dictionary = {}) -> void: begun.append([id, who, meta])
	func end(id: StringName) -> void: ended.append(id)


func _test_stats_report() -> void:
	_section("stats_report is one switch for any game, and an old name follows it")

	var calls: Array = []
	var apply := func(on: bool) -> GSResult:
		calls.append(on)
		return GSResult.success(on)
	var cv := _module.bind_stats_report(apply, PackedStringArray(["old_stats_report"]))
	var old: GSConVar = _module.console.find_cvar("old_stats_report")
	_check(cv != null and cv.get_string() == "1", "stats_report is on by default")
	_check(old != null and calls == [true], "the old name is registered and the default applies once at boot", str(calls))
	var _r1 := cv.set_value("0")
	_check(calls == [true, false] and old.get_string() == "0", "stats_report 0 opts out once and moves the old name", str(calls))
	var _r2 := old.set_value("1")
	_check(cv.get_string() == "1" and calls == [true, false, true], "the old name turns the new one on, once", str(calls))
	var _r3 := cv.set_value("1")
	_check(calls.size() == 3, "setting the value it already has applies nothing")
	calls.clear()
	var again := _module.bind_stats_report(apply, PackedStringArray(["old_stats_report"]))
	var _r4 := again.set_value("0")
	_check(again == cv and calls == [true, false], "a second bind replaces the first handler", str(calls))
	var res := GSGameStatsReport.apply_default(_module, true)
	_check(not res.ok, "the default apply refuses, not crashes, with no real tracker")
	_check(_module.points == null, "with no app id or key there is no points reporter")
	_check(not _module.report_points(null, "probe").ok, "and a points event is refused")

	# `again` is the test's own second reference to cv.
	again = null
	# A signal connection that captures its own cvar is a cycle that shows as "leaked objects at exit".
	var plain := _module.add_cvar("plain_ref_probe", "0")
	_check(cv.get_reference_count() == plain.get_reference_count() and old.get_reference_count() == plain.get_reference_count(),
		"binding stats_report leaves no reference cycle on its cvars", "%d %d %d" % [cv.get_reference_count(), old.get_reference_count(), plain.get_reference_count()])
	_done()


## A game's progress node: both trackers, neither registered.
class _Progress extends Node:
	var stats := Node.new()
	var achievements := Node.new()
	var boards := _OwnBoards.new()
	func _init() -> void:
		add_child(stats)
		add_child(achievements)
	func set_reporting(_on: bool) -> GSResult:
		return GSResult.success(true)


func _test_stats_holders() -> void:
	_section("the switch and the quit find a game's own trackers, registered or not")
	var report: GDScript = load("res://addons/gs_game/runtime/gs_game_stats_report.gd")
	var progress := _Progress.new()
	_check(report.tracker_of(null, progress.set_reporting) == progress.stats, "the stats tracker comes from the progress node")
	_check(report.achievements_of(null, progress.set_reporting) == progress.achievements, "and the achievement tracker beside it")
	_check(report.boards_of(null, progress.set_reporting) == progress.boards, "and the boards the game runs itself")
	progress.free()
	_done()


class _BoardsReporter extends RefCounted:
	var sent := 0
	func flush_all() -> GSResult:
		sent += 1
		return GSResult.success(0)


## A leaderboard manager as a game holds one.
class _OwnBoards extends RefCounted:
	var report_to_backbone := true
	var reporter := _BoardsReporter.new()


class _SlowTracker extends Node:
	signal answered
	var flushed := 0
	func flush() -> GSResult:
		flushed += 1
		await answered
		return GSResult.success(null)


func _test_stats_drain() -> void:
	_test_stats_holders()
	_section("a quit waits for unfiled numbers, but not for ever, and a late backbone client turns the report on")
	var applied: Array[bool] = []
	var tracker := _SlowTracker.new()
	add_child(tracker)
	var host := Node.new()
	add_child(host)
	var boards := _OwnBoards.new()
	var script: GDScript = load("res://addons/gs_game/runtime/gs_game_stats_drain.gd")
	var node: Node = script.attach(host, _server, func() -> void: applied.append(true), func() -> Array: return [tracker, null, boards])
	_check(script.attach(host, _server, node.get(&"reapply"), node.get(&"find_trackers")) == node, "a second bind keeps one drain")
	var fn := Callable(node, &"drain")
	if "drain_fns" in _server:
		_check((_server.get(&"drain_fns") as Array).count(fn) == 1, "the server's quit waits for it")
	else:
		_check(true, "this GameSpice Server has no drain to join")

	var ended: Array[bool] = []
	var wait := func() -> void:
		await fn.call()
		ended.append(true)
	wait.call()
	await get_tree().process_frame
	_check(tracker.flushed == 1 and ended.is_empty(), "the quit is held while the tracker files")
	_check(boards.reporter.sent == 1, "and the game's own boards are sent")
	tracker.answered.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	_check(ended.size() == 1, "and goes on once it has")
	node.set(&"deadline", 0.05)
	boards.report_to_backbone = false
	await fn.call()
	_check(boards.reporter.sent == 1, "boards kept on this server are not")
	_check(tracker.flushed == 2, "a site that never answers holds it only to the deadline")

	var client := Node.new()
	add_child(client)
	GSRegistry.register(&"gs_backbone_client", client)
	await get_tree().process_frame
	_check(applied.size() == 1, "a client registered after the module loaded applies the switch again", str(applied))
	host.free()
	if "drain_fns" in _server:
		_check((_server.get(&"drain_fns") as Array).find(fn) == -1, "an unloaded module leaves nothing behind")
	else:
		_check(true, "nothing to leave behind")
	client.free()
	tracker.free()
	_done()


## GameSpice Save's GSSaveCloud and its slots, as the cloud save calls them.
class _FakeCloud extends Node:
	signal answered
	var held := false
	var texts: Dictionary = {}
	var refuse: GSResult = null
	var log: Array[String] = []
	var open_seats: Dictionary = {}
	func is_available() -> bool: return true
	func worth_retry(_res: GSResult) -> bool: return false
	func flush_all() -> int: return 0
	func open(player: String) -> GSResult:
		log.append("open " + player)
		if held:
			await answered
		if refuse != null:
			return refuse
		open_seats[player] = _FakeSlots.new(texts, player)
		return GSResult.success(open_seats[player])
	func slots_of(player: String) -> Object: return open_seats.get(player)
	func close(player: String) -> void: log.append("close " + player)


class _FakeSlots extends RefCounted:
	var texts: Dictionary
	var player: String
	func _init(p_texts: Dictionary, p_player: String) -> void:
		texts = p_texts
		player = p_player
	func slots() -> PackedStringArray:
		return PackedStringArray(["main"]) if texts.has(player) else PackedStringArray()
	func load_slot(_slot: String) -> GSResult:
		if texts[player] == null:
			return GSResult.fail(GSError.CODE_INTEGRITY, "damaged")
		return GSResult.success({"payload": texts[player]})
	func save(_slot: String, payload: Dictionary) -> GSResult:
		texts[player] = payload
		return GSResult.success(null)


func _test_cloud_save() -> void:
	_section("a cloud save is read before it is written, and only for a signed-in player")
	_check(_module.cloud_save == null and not _module.save_to_cloud(null, {}), "a game that names no slot has no cloud save")

	var cloud := _FakeCloud.new()
	add_child(cloud)
	GSRegistry.register(&"gs_save_cloud", cloud)
	var saver: Node = load("res://addons/gs_game/runtime/gs_game_cloud_save.gd").attach(self, _server)
	var got: Array = []
	saver.connect(&"loaded", func(s: GSClientSession, payload: Dictionary) -> void: got.append([s.userid, payload]))
	if "drain_fns" in _server:
		_check((_server.get(&"drain_fns") as Array).has(Callable(cloud, &"flush_all")), "a quit waits for the unsent saves")
		(_server.get(&"drain_fns") as Array).clear()
	else:
		_check(true, "this GameSpice Server has no drain to join")

	var guest := _who(70, "guest:x", true)
	saver.call(&"join", guest)
	_check(cloud.log.is_empty() and not saver.call(&"save", guest, {"a": 1}), "a guest is not asked for and not saved")

	var ann := _who(71, "ann", false, {"scoped_key": "k-ann"})
	cloud.texts["k-ann"] = {"credits": 5}
	cloud.held = true
	saver.call(&"join", ann)
	_check(not saver.call(&"save", ann, {"credits": 0}) and cloud.texts["k-ann"] == {"credits": 5}, "nothing is written while the save is still being read")
	cloud.answered.emit()
	_check(got == [[71, {"credits": 5}]], "then the save arrives", str(got))
	_check(saver.call(&"save", ann, {"credits": 9}) and cloud.texts["k-ann"] == {"credits": 9}, "and a change is kept")
	saver.call(&"leave", ann)
	_check(cloud.log[-1] == "close k-ann" and not saver.call(&"save", ann, {}), "leaving closes it")

	saver.call(&"join", ann)
	saver.call(&"leave", ann)
	cloud.log.clear()
	cloud.answered.emit()
	_check(cloud.log == (["close k-ann"] as Array[String]) and got.size() == 1, "leaving while it is read closes it once and loads nothing", str(cloud.log))

	cloud.held = false
	var ben := _who(72, "ben", false, {"scoped_key": "k-ben"})
	saver.call(&"join", ben)
	_check(got[-1] == [72, {}], "a player with no save gets an empty one", str(got))
	cloud.texts["k-cat"] = null
	var cat := _who(73, "cat", false, {"scoped_key": "k-cat"})
	saver.call(&"join", cat)
	_check(got.size() == 2 and not saver.call(&"save", cat, {"credits": 1}), "a save that cannot be read is not written over")
	cloud.refuse = GSResult.fail(GSError.CODE_FORBIDDEN, "no")
	var dan := _who(74, "dan", false, {"scoped_key": "k-dan"})
	saver.call(&"join", dan)
	_check(got.size() == 2 and not saver.call(&"is_loaded", dan), "a refused read leaves the player unsaved")

	cloud.log.clear()
	remove_child(saver)
	saver.free()
	_check(cloud.log.size() == 2, "unloading closes everybody still open", str(cloud.log))
	GSRegistry.unregister_instance(&"gs_save_cloud", cloud)
	remove_child(cloud)
	cloud.free()
	_done()


func _test_stats_feed() -> void:
	_section("a tracker, when there is one, gets a session per seat and bots flagged")

	var roster := _module.roster
	var feed := _module.stats_feed
	_check(feed != null, "the module builds a stats feed")
	var t := _FakeTracker.new()
	feed.tracker = t

	var cy := _fake_session(7, 71, "Cy")
	var rob := _fake_session(0, 72, "Rob")
	rob.local = true
	roster.add(cy)
	roster.add(rob)
	_check(t.begun.size() == 2, "each seat begins a session", str(t.begun))
	_check(t.begun[0][1] == "Cy" and t.begun[0][2]["is_bot"] == false, "a player is not flagged a bot")
	_check(t.begun[1][2]["is_bot"] == true, "a bot is flagged")
	_check(not t.begun[1][2].has("tmc_user"), "no account claim rides along")
	_check(str(t.begun[0][0]).begins_with("u"), "the key is not an account id", str(t.begun[0][0]))

	roster.remove(cy)
	_check(t.ended.size() == 1 and t.ended[0] == t.begun[0][0], "leaving ends that session")
	feed.end_all()
	_check(t.ended.size() == 2 and feed.open_count() == 0, "an unload ends the rest")

	feed.tracker = null
	var before := t.begun.size()
	roster.remove(rob)
	var dee := _fake_session(8, 73, "Dee")
	roster.add(dee)
	_check(t.begun.size() == before and feed.open_count() == 0, "with no tracker nothing is reported and nothing errors")
	roster.remove(dee)
	_done()


class _FakeValues extends RefCounted:
	var v: Dictionary = {}
	func has(id: StringName) -> bool: return v.has(id)
	func get_value(id: StringName, fallback: float = 0.0) -> float: return float(v.get(id, fallback))
	func duplicate_values() -> _FakeValues:
		var c := _FakeValues.new()
		c.v = v.duplicate()
		return c
	func merge_from(other: _FakeValues, _schema: Object) -> void:
		for id in other.v:
			v[id] = float(v.get(id, 0.0)) + float(other.v[id])


class _FakeDef extends RefCounted:
	var id: StringName = &""
	var display_name := ""
	var column := "default"
	var visible := true
	var derived = null
	func format_value(x: float) -> String: return "%d" % x


class _FakeSchema extends RefCounted:
	var defs: Dictionary = {}
	func ids() -> PackedStringArray: return PackedStringArray(defs.keys())
	func find(id: StringName) -> _FakeDef: return defs.get(id)


class _FakeStore extends RefCounted:
	var lifetime: Dictionary = {}
	func values_for(key: StringName) -> GSResult:
		var out := _FakeValues.new()
		out.v = lifetime.get(key, {}).duplicate()
		return GSResult.success(out)


class _FakeBoardTracker extends RefCounted:
	var schema := _FakeSchema.new()
	var store := _FakeStore.new()
	var sessions: Dictionary = {}
	func begin(id: StringName, _who: String = "", _meta: Dictionary = {}) -> void: sessions[id] = _FakeValues.new()
	func end(id: StringName) -> void: sessions.erase(id)
	func has_player(id: StringName) -> bool: return sessions.has(id)
	func session_values(id: StringName) -> _FakeValues: return sessions[id]


func _test_stats_board() -> void:
	_section("the Tab board carries each stat this game and for life, and the list of stats")
	var feed := _module.stats_feed
	var board := _module.stats_board
	_check(board != null, "the module builds a stats board")
	var t := _FakeBoardTracker.new()
	for spec in [["kills", "Kills", "default", true], ["secret", "Secret", "hidden", true], ["off", "Off", "default", false]]:
		var d := _FakeDef.new()
		d.id = StringName(spec[0])
		d.display_name = spec[1]
		d.column = spec[2]
		d.visible = spec[3]
		t.schema.defs[d.id] = d
	feed.tracker = t
	var cy := _fake_session(7, 81, "Cy")
	t.store.lifetime[feed.key_for(cy)] = {&"kills": 40.0}
	_module.roster.add(cy)
	await get_tree().process_frame
	t.sessions[feed.key_for(cy)].v[&"kills"] = 3.0
	var f := board.fields(cy)
	_check(f.get("st_kills") == "3" and f.get("lt_kills") == "43", "this game's 3 and the lifetime 40 + 3", str(f))
	_check(not f.has("st_secret") and not f.has("st_off"), "a hidden or invisible stat is not sent", str(f))
	var cols: Array = board.extra().get("stat_columns", [])
	_check(cols.size() == 1 and cols[0]["key"] == "kills" and cols[0]["title"] == "Kills", "the list names only the shown stats", str(cols))
	_module.roster.remove(cy)
	feed.tracker = null
	_check(board.fields(cy).is_empty() and board.extra().is_empty(), "with no tracker nothing is sent")
	_done()


func _test_stats_keys() -> void:
	_section("stats keys: stable across a restart, scoped per server, never an account id")
	for f in [KEY_A, KEY_B]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(f))
	if not ResourceLoader.exists(GSGameStatsFeed.SCOPE_SCRIPT):
		_check(_feed_on(KEY_A).key_for(_who(1, "backbone:ann")) == &"u1", "without gs-user a key is the seat's")
		_done()
		return
	var boot1 := _feed_on(KEY_A)
	var ann := String(boot1.key_for(_who(1, "backbone:ann")))
	var bob := String(boot1.key_for(_who(2, "backbone:bob")))
	var guest := String(boot1.key_for(_who(3, "guest:dev-1", true)))
	_check(ann.length() == 22 and not ann.begins_with("backbone:") and not ann.contains("ann"), "a member's key is a scoped pseudonym", ann)
	_check(ann != bob, "two identities never share a key")
	_check(guest.length() == 22 and guest != ann and guest != bob, "a guest gets a scoped key of their own", guest)
	_check(FileAccess.file_exists(KEY_A), "the scope key is kept for the next boot")

	var boot2 := _feed_on(KEY_A)
	_check(String(boot2.key_for(_who(1, "backbone:bob"))) == bob, "after a restart the same identity on a reused seat id gets its old key")
	_check(String(boot2.key_for(_who(9, "backbone:ann"))) == ann, "and a reconnect on a new seat id does too")
	_check(String(boot2.key_for(_who(4, "guest:dev-1", true))) == guest, "a guest's device keeps its key across the restart")

	var other := _feed_on(KEY_B)
	_check(String(other.key_for(_who(1, "backbone:ann"))) != ann, "another server derives another key for the same member")
	_check(String(other.key_for(_who(3, "guest:dev-1", true))) != guest, "and for the same guest")

	var issued := _who(5, "backbone:cy", false, {"scoped_key": "SiteIssuedKey_0123456789"})
	_check(boot1.key_for(issued) == &"SiteIssuedKey_0123456789", "a key the backbone issued wins over a derived one")
	var plat := _who(6, "backbone:dee")
	var held := _FakePlatformPlayer.new()
	held.k = "ProfileKey_abcdefghijkl"
	plat.data["platform"] = held
	_check(boot1.key_for(plat) == &"ProfileKey_abcdefghijkl", "gs-platform's profile key wins over both")
	var late := _who(12, "backbone:fay")
	var first := boot1.key_for(late)
	late.data["platform"] = held
	_check(boot1.key_for(late) == first, "a profile key attached after the first ask does not change the key by itself")
	_check(boot1.upgrade(late) and boot1.key_for(late) == &"ProfileKey_abcdefghijkl", "upgrade() moves the seat to the profile key, deliberately")
	_check(not boot1.upgrade(late), "and only once")
	var lt := _FakeTracker.new()
	boot1.tracker = lt
	var gina := _who(13, "backbone:gina")
	boot1._on_seated(gina)
	gina.data["platform"] = held
	boot1.upgrade(gina)
	_check(lt.ended.size() == 1 and lt.begun.size() == 2 and lt.begun[1][0] == &"ProfileKey_abcdefghijkl", "an open session is ended under the old key and begun under the new", str(lt.begun))
	boot1.tracker = null
	boot1.forget(12)
	boot1.forget(13)
	var bot := _who(7, "")
	bot.local = true
	_check(boot1.key_for(bot) == &"u7", "a bot keeps its seat's key")
	_check(String(boot1.key_for(_who(8, "guest:dev-1", true))) == guest + "-8", "a second seat on one uid at once does not merge into the first")

	var t := _FakeTracker.new()
	var roster := _module.roster
	var feed := _module.stats_feed
	feed.tracker = t
	feed.scope_key_file = KEY_A
	var eve := _who(11, "backbone:ann")
	roster.add(eve)
	_check(t.begun.size() == 1 and String(t.begun[0][0]) == ann, "a seat opens its session under the stable key", str(t.begun))
	roster.remove(eve)
	feed.open_sessions = false
	roster.add(eve)
	_check(t.begun.size() == 1 and feed.key_for(eve) == StringName(ann), "open_sessions off: no session, the key still answers")
	roster.remove(eve)
	feed.open_sessions = true
	feed.tracker = null
	for f in [KEY_A, KEY_B]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(f))
	_done()

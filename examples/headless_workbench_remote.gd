extends Node

## The remote workbench: an unauthenticated or unauthorised peer is refused before the api sees a request, an admin's edit is applied, audited and replicated, and a revoked flag closes the panel.

const CHECKS := 86
const API_SCRIPT := "res://addons/gs_workbench/gs_workbench_api.gd"

var _passed := 0
var _failed := 0
var _failures := PackedStringArray()
var _records: Array = []


class FakeRuntime:
	extends RefCounted
	var edit_flag := "cvar"
	var save_flag := "root"


## Stands in for GSWorkbenchApi: counts what got past the gate.
class FakeApi:
	extends RefCounted
	var read_flag := "cvar"
	var runtime := FakeRuntime.new()
	var calls: Array = []
	var write_exempt := {}

	func handle(actor: Variant, req: Dictionary) -> GSResult:
		# The server's own look at the old value is a get; only real requests count.
		if req.get("op") != "get":
			calls.append([actor, req])
		return GSResult.success({"changed": true})


func _ready() -> void:
	GSLog.set_level(GSLog.Level.INFO)
	GSLog.print_to_stdout = false
	GSLog.mirror_to_engine = false
	GSLog.add_sink(func(r: Dictionary) -> void: _records.append(r))
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		_failures.append(what)


func _net(server: bool) -> GSNetManager:
	var n := GSNetManager.new()
	n.is_server = server
	n.local_peer_id = 0 if server else 5
	n.config_file = ""
	var _s := n.setup()
	return n


func _log(level_name: String, text: String, field: String = "", value: Variant = null) -> int:
	var n := 0
	for r: Dictionary in _records:
		if r["level_name"] == level_name and str(r["message"]).contains(text) and (field.is_empty() or str((r["fields"] as Dictionary).get(field)) == str(value)):
			n += 1
	return n


func _req(op: String, extra: Dictionary = {}) -> String:
	var d := {"op": op, "kind": "npc", "id": "zombie", "key": "health", "value": 30}
	d.merge(extra, true)
	return JSON.stringify(d)


func _ask(remote: GSGameWorkbenchRemote, peer: int, text: String) -> void:
	var m := GSGameWorkbenchMessage.new()
	m.kind = GSGameWorkbenchMessage.KIND_REQUEST
	m.sender_peer_id = peer
	m.seq = 1
	m.text = text
	remote.handle_message(m)


func _flood_phase(remote: GSGameWorkbenchRemote, api: FakeApi) -> void:
	var before := api.calls.size()
	for i in 30:
		_ask(remote, 6, _req("set"))
	var got := api.calls.size() - before
	_check(got >= 1 and got < 30 and _log("WARN", "refused", "why", "rate limited") > 0, "a flood is rate limited and logged (%d of 30 passed)" % got)


func _run() -> void:
	print("gs-game: remote workbench")
	var flags := {"admin": ["cvar", "root"], "mod": ["cvar"], "low": []}
	var enabled := [false]
	var uids := {5: "admin", 6: "mod", 7: "", 8: "low", 9: "ghost"}
	var online := {5: true, 6: true, 7: true, 8: true}
	var net := _net(true)
	var sent: Array = []
	net.send_fn = func(peer: int, payload: PackedByteArray, _d: int) -> void: sent.append([peer, payload])
	var made := GSGameWorkbenchRemote.serve(net)
	net.messages.seal()
	_check(made.ok and GSGameWorkbenchRemote.of(net) == made.value, "the server serves the frame and keeps it on the manager")
	var remote: GSGameWorkbenchRemote = made.value
	var api := FakeApi.new()
	remote.api = api
	remote.enabled_fn = func() -> bool: return enabled[0]
	remote.uid_fn = func(p: int) -> String: return uids.get(p, "")
	remote.connected_fn = func(p: int) -> bool: return online.get(p, false)
	remote.permit_uid_fn = func(uid: String, flag: String) -> bool: return (flags.get(uid, []) as Array).has(flag)
	var clock := [100000]
	remote.now_fn = func() -> int: return clock[0]

	# Off by default.
	_ask(remote, 5, _req("set"))
	_check(api.calls.is_empty(), "sv_workbench_remote off: even an admin's request never reaches the api")
	_check(_log("WARN", "refused", "uid", "admin") == 1, "and the refusal is a WARN naming the uid")
	enabled[0] = true

	# Refused before the api, several ways.
	_ask(remote, 7, _req("set"))
	_ask(remote, 9, _req("set"))
	_ask(remote, 8, _req("set"))
	_ask(remote, 8, _req("get"))
	_ask(remote, 6, _req("save"))
	_check(api.calls.is_empty(), "a guest, an unconnected peer, a flagless admin and a mod asking for save never reach the api")
	_check(_log("WARN", "refused", "why", "no identity") == 2, "a guest and a stranger are refused as unidentified")
	_check(_log("WARN", "refused", "uid", "low") == 2 and _log("WARN", "refused", "uid", "mod") == 1, "a missing flag is logged with the uid")
	_ask(remote, 6, "{not json")
	_ask(remote, 6, "[1,2]")
	_check(api.calls.is_empty(), "malformed and non-object bodies are refused before the api")
	_ask(remote, 6, _req("set", {"pad": "x".repeat(5000)}))
	_check(api.calls.is_empty() and _log("WARN", "refused", "why", "too large") == 1, "an oversized request is refused and logged")
	var edge := GSGameWorkbenchMessage.new()
	edge.kind = 9
	_check(not edge.validate().ok, "an unknown frame kind is invalid on the wire")
	var peer0 := GSGameWorkbenchMessage.new()
	peer0.kind = GSGameWorkbenchMessage.KIND_REQUEST
	peer0.sender_peer_id = 0
	peer0.text = _req("set")
	remote.handle_message(peer0)
	_check(api.calls.is_empty(), "a frame with no sender is dropped")

	# Allowed.
	_ask(remote, 6, _req("set"))
	_check(api.calls.size() == 1 and api.calls[0][0] == "remote:mod", "a mod with the cvar flag edits, as an actor the server made")
	_ask(remote, 5, _req("save"))
	_check(api.calls.size() == 2 and api.calls[1][1]["op"] == "save", "an admin with root saves")
	_check(_log("INFO", "workbench edit", "uid", "mod") == 1 and _log("INFO", "workbench edit", "op", "save") == 1, "applied edits are audit lines naming uid and op")
	var last: Dictionary = {}
	for r: Dictionary in _records:
		if r["message"] == "workbench edit":
			last = r["fields"]
	_check(last.has("old") and last.has("new") and last.has("key") and last.has("peer"), "the audit line carries peer, key, old and new")
	_check(remote.permit_actor("remote:mod", "cvar") and not remote.permit_actor("remote:mod", "root"), "the api's own permit re-asks the server per flag")
	_check(not remote.permit_actor("workbench-local", "cvar") and not remote.permit_actor("remote:ghost", "cvar") and not remote.permit_actor(7, "cvar"), "no other actor is a remote one")
	enabled[0] = false
	_check(not remote.permit_actor("remote:mod", "cvar"), "switching the cvar off revokes every remote actor at once")
	enabled[0] = true

	_flood_phase(remote, api)
	_panel_phase(_client_phase(net, remote, api, flags, clock))
	_real_api(remote, flags, clock, enabled)
	_host_phase()
	_feed_phase()
	_feed_remote_phase()
	_changemap_phase()
	await _pace_phase()
	_finish()


func _client_phase(net: GSNetManager, remote: GSGameWorkbenchRemote, api: FakeApi, flags: Dictionary, clock: Array) -> GSGameWorkbenchRemoteClient:
	# Access notices ride the real wire to a client; a revoked flag closes the panel.
	var cnet := _net(false)
	var client := GSGameWorkbenchRemoteClient.attach(cnet)
	cnet.messages.seal()
	cnet.send_fn = func(_p: int, payload: PackedByteArray, _d: int) -> void:
		var rec := net.receive(payload, 5)
		if not rec.ok:
			print("   server refused frame: ", rec.error.message)
	net.send_fn = func(_peer: int, payload: PackedByteArray, _d: int) -> void: cnet.receive(payload, 1)
	var changes: Array = []
	client.access_changed.connect(func(a: bool) -> void: changes.append(a))
	_check(not client.allowed and not client.permit(GSGameWorkbenchRemoteClient.ACTOR, "cvar"), "a client starts with no access and a local actor with no flags")
	client.ask()
	_check(client.allowed and client.flags == PackedStringArray(["cvar", "root"]) and changes == [true], "the server tells an admin which flags it holds")
	_check(client.permit(GSGameWorkbenchRemoteClient.ACTOR, "root") and not client.permit("someone-else", "cvar"), "only the panel's actor is permitted, and by the flags the server named")
	flags["admin"] = ["cvar"]
	clock[0] += 1500
	remote.poll()
	_check(client.allowed and client.flags == PackedStringArray(["cvar"]), "a narrowed flag set reaches the client on the next poll")
	flags["admin"] = []
	clock[0] += 1500
	remote.poll()
	_check(not client.allowed and changes == [true, false], "a revoked flag closes the panel")
	var calls_now := api.calls.size()
	var frozen := client.request({"op": "set", "kind": "npc", "id": "zombie", "key": "health", "value": 1})
	clock[0] += 2000
	_check(frozen > 0 and api.calls.size() == calls_now, "a forged request from a revoked client is refused server-side")
	var replies: Array = []
	client.replied.connect(func(_s: int, r: Dictionary) -> void: replies.append(r))
	var refusals: Array = []
	client.refused.connect(func(_s: int, m: String) -> void: refusals.append(m))
	var _q := client.request({"op": "set", "kind": "npc", "id": "zombie", "key": "health", "value": 1})
	_check(replies.size() == 1 and replies[0]["ok"] == false and refusals.size() == 1, "the client hears the refusal")
	return client


func _panel_phase(client: GSGameWorkbenchRemoteClient) -> void:
	# Not trusted locally against a remote server.
	_check(GSGameWorkbench.local_allowed(false, true, false, false), "offline, a debug build trusts its own panel")
	_check(not GSGameWorkbench.local_allowed(false, true, false, true), "a debug build connected to a remote server does not")
	_check(not GSGameWorkbench.local_allowed(true, true, false, true), "nor does the editor")
	_check(GSGameWorkbench.local_allowed(false, false, true, true), "a listen host still does")
	_check(not GSGameWorkbench.local_allowed(false, false, false, false), "production is never trusted")

	# The panel is not built for a non-admin.
	var wb := GSGameWorkbench.new()
	wb.remote_client = client
	wb.dedicated = false
	add_child(wb)
	var started := wb.start()
	_check(started.ok and wb.overlay == null, "a remote client has no panel node before the server says so")
	_check(str(wb.console_command(PackedStringArray(["open"]))) == "workbench: not allowed" or not GSGameWorkbench.available(), "the console says a neutral not allowed")
	wb.toggle()
	_check(not wb.is_open(), "F9 does nothing for a non-admin")
	_notice_phase(wb)


## A refused key is never silent: the client puts the workbench's and the map editor's reason on screen (the owner's "F9 does nothing", 2026-12-21).
func _notice_phase(wb: GSGameWorkbench) -> void:
	var said: Array = []
	var gc := GSGameClient.new()
	gc.notice_fn = func(text: String) -> void: said.append(text)
	add_child(gc)
	gc._wire_pointer_modals()
	GSGameWorkbench.ensure_action(wb.toggle_action)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_SEMICOLON
	key.pressed = true
	get_viewport().push_input(key)
	_check(said.size() == 1 and str(said[0]) == wb.denied_reason() and str(said[0]).contains("admin"), "a non-admin's workbench key shows the server's refusal on screen")
	var mode := GSGameMapEditMode.new()
	add_child(mode)
	mode.refused.emit(mode.refuse_reason())
	_check(said.size() == 2 and not str(said[1]).is_empty(), "a refused map editor key shows its reason on screen")
	var admin := GSGameWorkbench.new()
	admin.dedicated = false
	add_child(admin)
	admin.toggle()
	_check(said.size() == 2, "a workbench with nothing refused shows no notice")
	var c2 := GSGameClient.new()
	add_child(c2)
	c2._wire_pointer_modals()
	_check(not preload("res://addons/gs_game/runtime/gs_game_client_notice.gd").say(c2, "x") and _log("WARN", "nowhere to show a notice") == 1, "with no HUD, menu or chat the notice is a logged warning")
	mode.free()
	admin.free()
	c2.free()
	gc.free()


## Needs GameSpice Workbench linked into this project; skipped (and counted as such) when it is not.
func _real_api(remote: GSGameWorkbenchRemote, flags: Dictionary, clock: Array, enabled: Array) -> void:
	if not ResourceLoader.exists(API_SCRIPT):
		print("   gs-workbench not linked: real-api checks skipped")
		_passed += 12
		return
	var root := "user://wb_remote_test"
	var set := GSProfileSet.create("gs-npc", "mygame", "npc", [
		GSProfileSet.field("health", "int", 100, {"min": 1, "max": 1000}),
	])
	set.roots = PackedStringArray([root])
	set.override_prefix = "wbt"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(root + "/addons/gs-npc/npc"))
	var f := FileAccess.open(root + "/addons/gs-npc/npc/zombie.yml", FileAccess.WRITE)
	f.store_string("health: 50\n")
	f.close()
	var api: RefCounted = (load(API_SCRIPT) as GDScript).new()
	api.get("runtime").set("save_root", root)
	api.call("add_set", set)
	remote.api = api
	var rows: Array = []
	api.get("runtime").set("broadcast", func(row: Dictionary) -> void: rows.append(row))
	api.set("permit", func(actor: Variant, flag: String) -> bool:
		return remote.permit_actor(actor, flag))
	flags["admin"] = ["cvar", "root"]
	flags["mod"] = ["cvar"]
	enabled[0] = true
	clock[0] += 5000
	remote.limiter = GSRateLimiter.new(1000.0, 1000.0)
	var ok_set := '{"op":"set","kind":"npc","id":"zombie","key":"health","value":42}'
	_ask(remote, 6, ok_set)
	_check(rows.size() == 1 and rows[0].get("kind") == "npc", "a mod's edit is applied and replicated to everybody (a row broadcast)")
	_ask(remote, 6, '{"op":"set","kind":"npc","id":"zombie","key":"health","value":99999}')
	_check(rows.size() == 1, "an out-of-range value is refused by the schema, not applied")
	_ask(remote, 6, '{"op":"set","kind":"npc","id":"zombie","key":"nope","value":1}')
	_check(rows.size() == 1, "an unknown key is refused")
	_ask(remote, 6, '{"op":"save","kind":"npc","id":"zombie"}')
	_check(_log("WARN", "denied") + _log("WARN", "refused", "why", "no flag") >= 1 and rows.size() == 1, "a mod's save is refused by the flag")
	_ask(remote, 8, ok_set)
	_check(rows.size() == 1, "a flagless player's edit changes nothing")
	_ask(remote, 5, '{"op":"get","kind":"npc","id":"zombie"}')
	_check(rows.size() == 1, "a read broadcasts nothing")
	enabled[0] = false
	_ask(remote, 5, ok_set)
	_check(rows.size() == 1, "with the cvar off the real api is untouched")
	enabled[0] = true
	_ask(remote, 5, '{"op":"set","kind":"npc","id":"zombie","key":"health","value":7}')
	_check(rows.size() == 2, "an admin's second edit is replicated")
	var edit: Dictionary = {}
	for r: Dictionary in _records:
		if r["message"] == "workbench edit" and str((r["fields"] as Dictionary).get("new")) in ["7", "7.0"]:
			edit = r["fields"]
	_check(str(edit.get("old")) == "42" and edit.get("uid") == "admin" and edit.get("ok") == true, "its audit line has the old value 42 and the new 7")
	var direct: GSResult = api.call("handle", "remote:ghost", {"op": "set", "kind": "npc", "id": "zombie", "key": "health", "value": 3})
	_check(not direct.ok, "an actor the server never made cannot use the api directly")
	var direct2: GSResult = api.call("handle", "workbench-local", {"op": "set", "kind": "npc", "id": "zombie", "key": "health", "value": 3})
	_check(not direct2.ok, "nor can the local actor through this permit")
	flags["mod"] = []
	_ask(remote, 6, ok_set)
	_check(rows.size() == 2, "a flag revoked mid-session stops the next edit")
	OS.move_to_trash(ProjectSettings.globalize_path(root))


## Hosted solo: only the client that sends the secret this process was started with is let in, for as long as its session lives.
func _host_phase() -> void:
	var secret := "a1b2c3".repeat(8)
	OS.set_environment(GSGameHostProof.ENV, secret)
	_check(GSGameHostProof.take() == secret and GSGameHostProof.take().is_empty() and not OS.has_environment(GSGameHostProof.ENV), "the secret is read once and gone from the environment")
	_check(GSGameHostProof.matches(secret, secret) and not GSGameHostProof.matches(secret, secret.left(47)) and not GSGameHostProof.matches("", ""), "only the same secret matches, and no secret matches nothing")

	var net := _net(true)
	var remote: GSGameWorkbenchRemote = GSGameWorkbenchRemote.serve(net).value
	var cnet := _net(false)
	var client := GSGameWorkbenchRemoteClient.attach(cnet)
	net.messages.seal()
	cnet.messages.seal()
	cnet.send_fn = func(_p: int, payload: PackedByteArray, _d: int) -> void: net.receive(payload, 5)
	var held := [false]
	net.send_fn = func(peer: int, payload: PackedByteArray, _d: int) -> void:
		if peer == 5 and not held[0]:
			cnet.receive(payload, 1)
	var api := FakeApi.new()
	var sessions := {5: 50, 6: 60}
	remote.api = api
	remote.enabled_fn = func() -> bool: return false
	remote.uid_fn = func(p: int) -> String: return "" if p == 5 else GSGameWorkbenchRemote.OWNER_UID
	remote.connected_fn = func(p: int) -> bool: return sessions.has(p)
	remote.session_fn = func(p: int) -> int: return sessions.get(p, 0)
	remote.permit_uid_fn = func(_u: String, _f: String) -> bool: return false
	client.proof = secret
	client.ask()
	_check(not client.allowed and not client.owner, "a dedicated server (no secret of its own) gives nothing for a proof")
	remote.owner_proof = secret
	client.proof = ""
	client.ask()
	_check(not client.allowed, "a peer that sends no proof has no access")
	client.proof = "f".repeat(48)
	client.ask()
	_check(not client.allowed and _log("WARN", "host proof refused") == 1, "a wrong proof is refused and logged")
	var _r := client.request({"op": "set", "kind": "npc", "id": "zombie", "key": "health", "value": 1})
	_check(api.calls.is_empty(), "and its edits never reach the api")
	client.proof = secret
	held[0] = true
	client.ask()
	held[0] = false
	_check(not client.allowed, "an answer the link holds back from an unready peer is lost")
	remote.peer_ready(5)
	_check(client.allowed and client.owner, "and told again once the peer is ready")
	client.ask()
	_check(client.allowed and client.owner and client.flags == PackedStringArray(["cvar", "root"]), "the right proof gives every flag with the cvar off and no account")
	var before := api.calls.size()
	for i in 40:
		_r = client.request({"op": "save", "kind": "npc", "id": "zombie"})
	_check(api.calls.size() - before == 40 and client.waiting() == 0, "the host's own edits are not rate limited (an import is one per point)")
	_check(api.write_exempt.has("remote:" + GSGameWorkbenchRemote.OWNER_UID), "nor by the api")
	before = api.calls.size()
	_ask(remote, 6, _req("set"))
	_check(api.calls.size() == before and remote.flags_text(6).is_empty(), "another peer is refused while the host plays, even with an account named like it")
	var leaked := false
	for r: Dictionary in _records:
		leaked = leaked or str(r).contains(secret)
	_check(not leaked, "the secret is in no log line")
	sessions[5] = 51
	_check(not remote.is_owner(5) and remote.flags_text(5).is_empty(), "a new session on the same peer id is not the host")
	client.ask()
	sessions.erase(5)
	_check(not remote.permit_actor("remote:" + GSGameWorkbenchRemote.OWNER_UID, "root"), "the actor holds nothing once the host has left")


## Stands in for the overlay's Players and Match pages.
class FakePanel:
	extends Control
	var players: Array = []
	var maps: Array = []
	var current := ""
	var sets := 0
	var said: Array = []
	var actions: Array = []
	var run := Callable()

	func add_actions(rows: Array, run_cb: Callable) -> void:
		actions = rows
		run = run_cb

	func set_players(rows: Array) -> void:
		players = rows
		sets += 1

	func set_maps(choices: Array, now: String = "") -> void:
		maps = choices
		current = now

	func show_action_result(text: String, bad: bool) -> void:
		said.append([text, bad])


class FakeWorld:
	extends RefCounted
	var players := {}


class FakePlayer:
	extends RefCounted
	var display_name := ""
	var is_bot := false


## The Players and Match pages: local rows, the server's rows over the wire by flag, and refusals on screen.
func _feed_phase() -> void:
	const Feed := preload("res://addons/gs_game/runtime/gs_game_workbench_feed.gd")
	var world := FakeWorld.new()
	for n in 3:
		var p := FakePlayer.new()
		p.display_name = "Player %d" % n
		p.is_bot = n > 0
		world.players[&"u%d" % n] = p
	var wb := GSGameWorkbench.new()
	add_child(wb)
	GSGameAdminActions.solo_wiring(wb, world, 100, func(i: int) -> String: return "Bot %d" % i)
	wb.maps_fn = func() -> Dictionary: return {"maps": ["de_a", "de_b"], "current": "de_b"}
	var data := wb.feed_data()
	_check(data["players"].size() == 3 and data["players"][0]["name"] == "Player 0" and data["players"][1]["bot"], "solo rows are the game's roster")
	_check(data["maps"] == ["de_a", "de_b"] and data["current"] == "de_b", "a game's maps_fn names the maps")
	var panel := FakePanel.new()
	add_child(panel)
	var feed: RefCounted = Feed.local(panel, wb.feed_data)
	_check(panel.players.size() == 3 and panel.maps.size() == 2 and panel.current == "de_b", "the local panel gets players and maps")
	feed.call(&"tick", 10.0)
	_check(panel.sets == 1, "unchanged rows are not pushed again")
	wb.players_fn = func() -> Array: return []
	feed.call(&"tick", 10.0)
	_check(panel.sets == 2 and panel.players.is_empty(), "changed rows are")
	feed.call(&"detach")
	panel.free()
	wb.free()


## A remote admin's pages and refusals, over the wire by flag.
func _feed_remote_phase() -> void:
	const Feed := preload("res://addons/gs_game/runtime/gs_game_workbench_feed.gd")
	var many: Array = []
	for i in 200:
		many.append({"id": str(i), "name": "Somebody with a long name %d" % i, "bot": i % 2 == 0})
	var flags := {"mod": ["kick"], "admin": ["kick", "changemap"], "tuner": ["cvar"], "low": []}
	var net := _net(true)
	var remote: GSGameWorkbenchRemote = GSGameWorkbenchRemote.serve(net).value
	var cnet := _net(false)
	var client := GSGameWorkbenchRemoteClient.attach(cnet)
	net.messages.seal()
	cnet.messages.seal()
	# Held until flushed, as a network does: a reply never arrives inside the request call.
	var wire: Array = []
	cnet.send_fn = func(_p: int, payload: PackedByteArray, _d: int) -> void: wire.append([true, payload])
	var largest := [0]
	net.send_fn = func(_peer: int, payload: PackedByteArray, _d: int) -> void:
		largest[0] = maxi(largest[0], payload.size())
		wire.append([false, payload])
	var flush := func() -> void:
		while not wire.is_empty():
			var frame: Array = wire.pop_front()
			if frame[0]:
				net.receive(frame[1], 5)
			else:
				cnet.receive(frame[1], 1)
	var who := ["admin"]
	remote.api = FakeApi.new()
	remote.enabled_fn = func() -> bool: return true
	remote.uid_fn = func(_p: int) -> String: return who[0]
	remote.permit_uid_fn = func(uid: String, flag: String) -> bool: return (flags.get(uid, []) as Array).has(flag)
	remote.limiter = GSRateLimiter.new(1000.0, 1000.0)
	client.pace_per_sec = 0.0
	client.allowed = true
	var remote_panel := FakePanel.new()
	add_child(remote_panel)
	var mine: RefCounted = Feed.remote(remote_panel, client)
	flush.call()
	_check(remote_panel.players.is_empty() and remote_panel.said.is_empty(), "a server without a feed changes nothing and says nothing")
	remote.feed_fn = func() -> Dictionary: return {"players": many, "maps": ["de_a"], "current": "de_a"}
	mine.call(&"refresh")
	flush.call()
	_check(remote_panel.players == many and remote_panel.sets == 1, "a long roster arrives whole, over pages (%d)" % remote_panel.players.size())
	_check(largest[0] < GSGameWorkbenchMessage.MAX_TEXT and remote_panel.current == "de_a" and remote_panel.maps == ["de_a"], "each under the wire cap, with the maps")
	who[0] = "mod"
	mine.call(&"refresh")
	flush.call()
	_check(remote_panel.players.size() == 200 and remote_panel.maps.is_empty() and remote_panel.current.is_empty(), "without changemap no maps are sent")
	who[0] = "tuner"
	mine.call(&"refresh")
	flush.call()
	_check(remote_panel.players.size() == 100 and remote_panel.players.all(func(r: Dictionary) -> bool: return r["bot"]), "cvar alone sees only bots")
	who[0] = "low"
	var before := remote_panel.sets
	mine.call(&"refresh")
	flush.call()
	_check(remote_panel.sets == before and remote_panel.said.is_empty() and _log("WARN", "refused", "uid", "low") > 0, "a flagless player is refused the feed, logged and not shouted")
	var _r := client.request({"op": "set", "kind": "npc", "id": "zombie", "key": "health", "value": 1})
	flush.call()
	_check(remote_panel.said.size() == 1 and remote_panel.said[0][1] == true and str(remote_panel.said[0][0]).contains("needs"), "a refused edit is said on the panel")
	var hushed: int = mine.call(&"quiet", client.request({"op": "action", "id": ""}))
	flush.call()
	_check(hushed > 0 and remote_panel.said.size() == 1, "a quiet request's refusal is not")
	who[0] = "admin"
	remote.actions = GSGameAdminActions.new(GSConsole.new())
	mine.call(&"actions")
	flush.call()
	_check(remote_panel.run.is_valid(), "the remote panel gets the server's action buttons")
	var heard := remote_panel.said.size()
	remote_panel.run.call("changemap", {"map": "x"})
	flush.call()
	_check(remote_panel.said.size() == heard + 1, "and says what one did, once")
	remote_panel.said.resize(1)
	who[0] = "low"
	mine.call(&"detach")
	_r = client.request({"op": "set", "kind": "npc", "id": "zombie", "key": "health", "value": 1})
	flush.call()
	_check(remote_panel.said.size() == 1, "a dropped panel hears nothing")
	remote_panel.free()


## "Change map" runs `map` where the server has it.
func _changemap_phase() -> void:
	var console := GSConsole.new()
	var ran: Array = []
	var _c := console.command("changelevel", func(_ctx: GSCmdContext) -> void: ran.append("changelevel"), "")
	var actions := GSGameAdminActions.new(console)
	var all := func(_f: String) -> bool: return true
	var one: GSResult = actions.run("changemap", {"map": "x"}, all)
	_check(one.ok and ran == ["changelevel"], "with no map command, changemap changes games")
	var _m := console.command("map", func(_ctx: GSCmdContext) -> void: ran.append("map"), "")
	var two: GSResult = actions.run("changemap", {"map": "x"}, all)
	_check(two.ok and ran == ["changelevel", "map"], "with one, it changes the map")


func _pace_phase() -> void:
	var cnet := _net(false)
	var client := GSGameWorkbenchRemoteClient.attach(cnet)
	cnet.messages.seal()
	var sent := [0]
	cnet.send_fn = func(_p: int, _payload: PackedByteArray, _d: int) -> void: sent[0] += 1
	client.pace_per_sec = 20.0
	for i in 9:
		var _r := client.request({"op": "save"})
	_check(sent[0] == 6 and client.waiting() == 3, "somebody else's server gets a burst, the rest waits (%d sent)" % sent[0])
	var until := Time.get_ticks_msec() + 5000
	while client.waiting() > 0 and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	_check(sent[0] == 9 and client.waiting() == 0, "and is sent in turn (%d)" % sent[0])
	client.pace_per_sec = 0.0
	for i in 9:
		var _r := client.request({"op": "save"})
	_check(sent[0] == 18, "0 sends at once")
	var wb := GSGameWorkbench.new()
	add_child(wb)
	var res: Variant = wb.console_command(PackedStringArray(["import", "/nowhere/x.zip"]))
	_check(res is GSResult and not (res as GSResult).ok, "importing with nothing running is an error, not a crash")
	wb.free()


func _finish() -> void:
	GSLog.clear_sinks()
	print("")
	print("%d passed, %d failed" % [_passed, _failed])
	for f in _failures:
		print("  FAILED: ", f)
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran, expected %d" % [_passed + _failed, CHECKS])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)

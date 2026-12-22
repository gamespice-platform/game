extends Node

## The workbench's Players and Match pages with no players_fn, solo_players_fn or maps_fn: solo (the workbench hangs
## under the client) and dedicated (it serves a module's netcode, outside the tree), bots included, and the map change.

const CHECKS := 16
const PORT := 27931

var _done := 0
var _failed := 0


class FakePlayer:
	extends RefCounted
	var display_name := ""
	var is_bot := false
	var player_id := 0

	func _init(p_name: String = "", bot: bool = false, id: int = 0) -> void:
		display_name = p_name
		is_bot = bot
		player_id = id


class FakeCatalogue:
	extends RefCounted

	func playable(_allowed: PackedStringArray) -> Array[StringName]:
		return [&"dust", &"nuke"]


## The shape the round games share.
class FakeGame:
	extends RefCounted
	var players := {&"u1": FakePlayer.new("Ann"), &"u2": FakePlayer.new("Bot Bo", true)}
	var catalogue := FakeCatalogue.new()
	var config := {"map_ids": PackedStringArray()}
	var map_doc := {"id": "dust"}

	func change_map_now(id: StringName) -> GSResult:
		if not catalogue.playable(config["map_ids"]).has(id):
			return GSResult.fail(GSError.CODE_INVALID, "no such map")
		map_doc = {"id": String(id)}
		return GSResult.success()


## A game that answers players() and its own map methods, whose players do not say who is a bot.
class ListGame:
	extends RefCounted
	var changed := ""

	func players() -> Array:
		return [FakePlayer.new("Cy", false, 7), FakePlayer.new("Dee", false, 900)]

	func workbench_maps() -> Dictionary:
		return {"maps": ["a", "b"], "current": "a"}

	func workbench_change_map(id: String) -> GSResult:
		changed = id
		return GSResult.success()


class FakeBridge:
	extends Node

	func bot_ids() -> Array[int]:
		return [900]


class Holder:
	extends Node
	var game: Object = null
	var bridge: Node = null


func _ready() -> void:
	await _run()
	var all := _done == CHECKS
	print("workbench match: %d passed, %d failed%s" % [_done - _failed, _failed, "" if all else " (ran %d of %d)" % [_done, CHECKS]])
	get_tree().quit(0 if _failed == 0 and all else 1)


func _check(ok: bool, what: String) -> void:
	_done += 1
	if not ok:
		_failed += 1
		printerr("FAIL: ", what)


func _names(rows: Array, bots_only: bool = false) -> Array:
	var out: Array = []
	for row: Dictionary in rows:
		if not bots_only or bool(row.get("bot", false)):
			out.append(row["name"])
	return out


func _ids(rows: Array) -> Array:
	return rows.map(func(r: Dictionary) -> String: return r["id"])


func _workbench() -> GSGameWorkbench:
	var wb := GSGameWorkbench.new()
	wb.config = {"enabled": false}
	wb.lazy_panel = true
	return wb


func _run() -> void:
	_solo()
	_other_shapes()
	await _dedicated()


func _solo() -> void:
	var client := Holder.new()
	var game := FakeGame.new()
	client.game = game
	add_child(client)
	var platform := Node.new()
	client.add_child(platform)
	var wb := _workbench()
	# Started before it is parented, as the clients do.
	var started := wb.start()
	_check(started.ok and wb.actions != null, "solo: the workbench starts")
	platform.add_child(wb)
	var data := wb.feed_data()
	_check(_names(data["players"]) == ["Ann", "Bot Bo"], "solo: the Players page has the roster")
	_check(_names(data["players"], true) == ["Bot Bo"], "solo: bots are marked")
	_check(data["maps"] == ["dust", "nuke"] and data["current"] == "dust", "solo: the Match page has the maps")
	_check(_ids(wb.action_rows()).has("changemap"), "solo: the change map row is offered")
	var res := wb.run_action("changemap", {"map": "nuke"})
	_check(res.ok and game.map_doc["id"] == "nuke", "solo: it changes the map")
	_check(not wb.run_action("changemap", {"map": "moon"}).ok, "solo: the game's refusal comes back")
	client.free()


func _other_shapes() -> void:
	var client := Holder.new()
	var game := ListGame.new()
	client.game = game
	client.bridge = FakeBridge.new()
	client.add_child(client.bridge)
	add_child(client)
	var wb := _workbench()
	wb.start()
	client.add_child(wb)
	var data := wb.feed_data()
	_check(_ids(data["players"]) == ["7", "900"] and _names(data["players"], true) == ["Dee"], "players() rows, bots by the bridge's ids")
	_check(data["maps"] == ["a", "b"], "workbench_maps names the maps")
	_check(wb.run_action("changemap", {"map": "b"}).ok and game.changed == "b", "workbench_change_map changes it")
	client.free()


func _dedicated() -> void:
	var config := GSServerConfig.new()
	config.hostname = "workbench match"
	config.port = PORT
	config.max_players = 4
	config.a2s_enabled = false
	config.query_enabled = false
	config.hibernate_when_empty = false
	config.startup_config = ""
	config.autoexec_config = ""
	config.stdin_console_enabled = false
	var server := GSServer.new()
	server.config = config
	server.config_file = ""
	server.auto_boot = false
	add_child(server)
	var booted: GSResult = await server.boot()
	_check(booted.ok, "dedicated: a server boots: %s" % str(booted.error))
	var session := GSClientSession.new(3, 5)
	session.display_name = "Human"
	session.state = GSClientSession.State.SPAWNED
	server._sessions[5] = session

	var module := Holder.new()
	var game := FakeGame.new()
	module.game = game
	add_child(module)
	var net := GSNetManager.new()
	net.is_server = true
	net.local_peer_id = 0
	net.config_file = ""
	module.add_child(net)
	var _set_up := net.setup()
	GSGameWorkbenchRemote.serve(net)
	var wb := _workbench()
	wb.dedicated = true
	wb.start()
	var remote := wb.serve_remote(net)
	_check(remote != null and not wb.is_inside_tree(), "dedicated: the workbench serves from outside the tree")
	var data: Dictionary = remote.feed_fn.call()
	_check(_names(data["players"]) == ["Human", "Bot Bo"], "dedicated: the session, then the game's bot: %s" % str(data["players"]))
	_check(_names(data["players"], true) == ["Bot Bo"], "dedicated: the bot is marked")
	_check(data["maps"].has("nuke") and data["current"] == "dust", "dedicated: the Match page has the maps: %s" % str(data))
	_check(wb.actions.run("changemap", {"map": "nuke"}, func(_f: String) -> bool: return true).ok and game.map_doc["id"] == "nuke", "dedicated: it changes the map")
	server._sessions.clear()
	wb.free()
	module.free()
	server.queue_free()

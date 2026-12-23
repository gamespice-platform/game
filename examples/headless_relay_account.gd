extends Node

## The line the website is sent names a signed-in sender by account id, and a guest by session.
##
##   godot --headless --path . res://examples/headless_relay_account.tscn

const RelayAccounts := preload("res://addons/gs_game/runtime/gs_game_relay_accounts.gd")

var _checks := 0
var _failed := 0


class Backbone extends RefCounted:
	var bodies: Array[Dictionary] = []

	func post_integration(_path: String, body: Dictionary) -> GSResult:
		bodies.append(body)
		return GSResult.success(null)

	func get_integration(path: String, _query: Dictionary) -> GSResult:
		return GSResult.success(path)


class Identity extends RefCounted:
	var uid := ""


class Line extends RefCounted:
	var sender_key := ""


func _ready() -> void:
	var server := GSServer.new()
	_join(server, 2, 5, "tmc:41")
	_join(server, 3, 6, "guest:abc")
	_join(server, 4, 7, "backbone:9")
	var services := GSGameServices.new()
	services.server = server
	var backbone := Backbone.new()
	var sender := RelayAccounts.new(services, backbone)

	_check(await _sent(sender, backbone, "5") == "tmc:41", "a signed-in sender goes out as the account")
	_check(await _sent(sender, backbone, "6") == "6", "a guest keeps the session number")
	_check(await _sent(sender, backbone, "7") == "backbone:9", "a backbone account too")
	_check(await _sent(sender, backbone, "99") == "99", "an unknown key is left alone")

	var row := {"player": {"name": "n", "gameId": "5"}, "body": "hi"}
	_note(sender, "5")
	server._sessions.erase(2)
	await sender.post_integration("chat", row)
	_check(backbone.bodies.back().player.gameId == "tmc:41", "a sender who left is still named")
	_check(row.player.gameId == "5", "the relay's own row is not rewritten")

	var got: GSResult = await sender.get_integration("chat/outbound", {})
	_check(got.value == "chat/outbound", "polling passes through")

	services.free()
	server.free()
	print("%d checks, %d failed" % [_checks, _failed])
	get_tree().quit(1 if _failed > 0 or _checks != 7 else 0)


func _join(server: GSServer, peer_id: int, userid: int, uid: String) -> void:
	var session := GSClientSession.new(userid, peer_id)
	var identity := Identity.new()
	identity.uid = uid
	session.identity = identity
	server._sessions[peer_id] = session


func _note(sender: RelayAccounts, key: String) -> void:
	var line := Line.new()
	line.sender_key = key
	sender.note(line, PackedInt32Array())


func _sent(sender: RelayAccounts, backbone: Backbone, key: String) -> String:
	_note(sender, key)
	await sender.post_integration("chat", {"player": {"name": "n", "gameId": key}})
	return backbone.bodies.back().player.gameId


func _check(ok: bool, what: String) -> void:
	_checks += 1
	_failed += 0 if ok else 1
	print(("  ok   " if ok else "  FAIL ") + what)

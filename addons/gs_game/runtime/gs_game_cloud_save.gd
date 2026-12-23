extends Node

## One cloud save per signed-in player, for any server module: [method join] a player, take their save from [signal loaded], [method save] whenever it changes, [method leave] them. GameSpice Save does the sending ([code]GSSaveCloud[/code]), looked up by path: without it [method attach] returns null.
##
## A guest is ignored. Nothing is written before [signal loaded], so a slow read never replaces a real save with a new player's.

## [param payload] is what [method save] stored last, or {} for a player with no save.
signal loaded(session: GSClientSession, payload: Dictionary)

const CHANNEL := "game.cloud_save"
const NODE_NAME := "CloudSave"
const CLOUD_SERVICE := &"gs_save_cloud"
const CLOUD_PATH := "res://addons/gs_save/runtime/gs_save_cloud.gd"
const _Points := preload("res://addons/gs_game/runtime/gs_game_points.gd")

## The save slot, 1-64 characters of a-z 0-9 _ -.
var slot: String = "main"
## GameSpice Save's GSSaveCloud.
var cloud: Node = null

## userid -> player key, from [method join] to [method leave].
var _keys: Dictionary[int, String] = {}
## player key -> the userid whose saves count: the seat that loaded last.
var _owners: Dictionary[String, int] = {}
## Seats whose open answered, and so must be closed.
var _opened: Dictionary[int, bool] = {}


## A saver under [param module], or null without GameSpice Save. The registered `gs_save_cloud` is used when there is one; otherwise one is made under [param server], where it outlives a module reload and `quit` waits for it.
static func attach(module: Node, server: Node, p_slot: String = "main") -> Node:
	var found := GSRegistry.get_node_service(CLOUD_SERVICE)
	if found == null:
		if not ResourceLoader.exists(CLOUD_PATH):
			return null
		found = (load(CLOUD_PATH) as GDScript).new()
		found.name = "GSSaveCloud"
		server.add_child(found)
	if "drain_fns" in server:
		var drains: Array[Callable] = server.get(&"drain_fns")
		var flush := Callable(found, &"flush_all")
		if not drains.has(flush):
			drains.append(flush)
	var saver: Node = new()
	saver.name = NODE_NAME
	saver.set(&"slot", p_slot)
	saver.set(&"cloud", found)
	module.add_child(saver)
	return saver


## [method attach] for a GSGameModule that names a slot, following its roster.
static func attach_module(module: GSGameModule) -> Node:
	var wanted := module._cloud_save_slot()
	if wanted == "" or module.server == null or module.roster == null:
		return null
	var saver := attach(module, module.server, wanted)
	if saver != null:
		saver.connect(&"loaded", module._cloud_save_loaded)
		saver.call(&"follow", module.roster)
	return saver


## Joins and leaves with [param roster]'s seats.
func follow(roster: GSGameRoster) -> void:
	roster.seated.connect(join)
	roster.unseated.connect(leave)


## Reads the save of the player on [param session] and emits [signal loaded]. Tries again through an outage for as long as they stay.
func join(session: GSClientSession) -> void:
	var key := _Points.key_of(session)
	if key == "" or _keys.has(session.userid) or not bool(cloud.call(&"is_available")):
		return
	var userid := session.userid
	_keys[userid] = key
	var wait := 1.0
	while true:
		var opened: GSResult = await cloud.call(&"open", key)
		if _keys.get(userid) != key:
			# They left while it was read.
			if opened.ok:
				cloud.call(&"close", key)
			return
		if opened.ok:
			_read(session, key, opened.value)
			return
		if not bool(cloud.call(&"worth_retry", opened)):
			_keys.erase(userid)
			GSLog.result(CHANNEL, "a player's save was not read, so nothing is saved for them", opened)
			return
		await get_tree().create_timer(maxf(wait, opened.error.retry_after)).timeout
		if _keys.get(userid) != key:
			return
		wait = minf(wait * 2.0, 60.0)


## Stores [param payload] as the player's save. False when nothing was stored: a guest, a save not [signal loaded] yet, or a newer seat of the same player owns it.
func save(session: GSClientSession, payload: Dictionary) -> bool:
	if session == null or not is_loaded(session):
		return false
	var slots: Object = cloud.call(&"slots_of", _keys[session.userid])
	if slots == null:
		return false
	var res: GSResult = slots.call(&"save", slot, payload)
	if not res.ok:
		GSLog.result(CHANNEL, "a player's save was refused", res)
	return res.ok


## Whether the player's save has been read, so [method save] will store one.
func is_loaded(session: GSClientSession) -> bool:
	var key: String = _keys.get(session.userid, "")
	return key != "" and _owners.get(key, 0) == session.userid


## The player left: what is unsent is sent, and they are forgotten.
func leave(session: GSClientSession) -> void:
	_drop(session.userid)


func _exit_tree() -> void:
	for userid: int in _keys.keys():
		_drop(userid)


func _drop(userid: int) -> void:
	var key: String = _keys.get(userid, "")
	_keys.erase(userid)
	if key == "" or not _opened.has(userid):
		return
	_opened.erase(userid)
	if _owners.get(key, 0) == userid:
		_owners.erase(key)
	if is_instance_valid(cloud):
		cloud.call(&"close", key)


func _read(session: GSClientSession, key: String, slots: Object) -> void:
	_opened[session.userid] = true
	var payload: Dictionary = {}
	if (slots.call(&"slots") as PackedStringArray).has(slot):
		var got: GSResult = slots.call(&"load_slot", slot)
		if not got.ok:
			GSLog.result(CHANNEL, "a player's save could not be read; it is left alone and nothing is saved for them", got)
			return
		payload = got.value["payload"]
	_owners[key] = session.userid
	loaded.emit(session, payload)

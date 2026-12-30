class_name GSGameAvatarActionClient
extends Node

## The client half of avatar actions: a key press plays on the local figure at once and is sent
## to the server; what the server relays plays on that peer's figure. An uploaded clip in a
## told loadout is fetched once through [member content_fn]. Built by [method GSGameClient.add_avatar_actions].

const CHANNEL := "game.avatar_action"
## The signed-in player's own avatar on the site's app API: `actions` holds what they equipped.
const OWN_AVATAR_PATH := "avatar"
const Models := preload("gs_game_avatar_models.gd")

var net: GSNetManager = null
var input: Object = null

## func(peer_id: int) -> Object with play_action(id: StringName, loop: bool, elapsed: float): the figure of that peer, or null.
var figure_fn: Callable = Callable()

## func() -> bool: true while a menu, a chat box or the like has the keyboard.
var blocked_fn: Callable = Callable()

## func(entry: Dictionary) -> GSResult (may await) of a Node3D holding the clip; the caller owns
## it. Null leaves uploaded clips unplayed (built-ins still play).
var content_fn: Callable = Callable()

## func(id: String) -> String: the site library's file url for an upload id, "" while the library is unread.
var url_fn: Callable = Callable()

## func(id: String) -> Dictionary: the site library's row for a wearable id (slot, bone, offset, sha256, url), empty while unread.
var wearable_row_fn: Callable = Callable()

## func(rows: Dictionary) -> GSResult of the input's actions; default GameSpice User Avatar's `from_backbone`, by path.
var actions_fn: Callable = Callable()

## A looping action this far in that the figure already plays was told twice (at the join and to our ask): left alone.
const RETOLD_SEC := 1.0

## Uploaded clip and avatar scenes kept in memory at once; past it the ones nobody present uses are freed first,
## then clips nobody waits for (the file cache still has them). 0 keeps every one.
var max_scenes := 64

## peer id -> session userid, as the server told; what the figure's bridge map is filled from.
var userids: Dictionary = {}
## peer id -> the games' player key for it (`u<userid>`), built once when told: [method _learn] runs per frame.
var _keys: Dictionary = {}
## peer id -> what [method _learn] wrote into the bridge's map, so it never touches the game's own entries.
var _seeded: Dictionary = {}

## peer id -> the entries the server said they have equipped.
var loadouts: Dictionary = {}

var _online := false
## Asks left for the loadouts; repeated, further apart each time, until one is answered (the first may
## leave before the connection is up).
var _ask_tries := 0
var _ask_wait := 0.0
var _ask_gap := 1.0
var _scenes: Dictionary = {}
var _fetching: Dictionary = {}
## Seconds an upload waits for its file (or for the loadout that names it) before it is let go.
const WAIT_SEC := 20.0
## peer id -> [id, loop, elapsed, msec when asked]: the upload to play on them once its clip is here, or the looping
## action once their figure is (a joiner is told before any is drawn). Without it the first play of every upload was
## lost to its own download.
var _waiting: Dictionary = {}
## peer id -> the wearable ids the server said they wear, and what is hung on which figure.
var worn: Dictionary = {}
var _wearers: Dictionary = {}
var _worn_on: Dictionary = {}
## Seconds until the next look at whether a figure appeared, or was rebuilt, since its wearables were hung.
var _wear_wait := 0.0
## Which peer wears which uploaded avatar model.
var models := Models.new()
## Wearable id -> when it was last fetched, so a failed download is not retried every second.
var _wear_tried: Dictionary = {}
## Whether the keys were last built with a placeholder url, to rebuild them once the library names the real one.
var _flags: Dictionary = {}
## The `enabled` last written to [member input] (1 on, 0 off, -1 not yet), so [method _process] writes it only on a change.
var _told_enabled := -1
var _account: Object = null
var _server_fn: Callable = Callable()
## Uploaded actions from the last own read, by id: what plays locally on a server that relays no loadout.
var _own: Dictionary = {}
var _frame: RefCounted = GSNativeHooks.make(&"GSSimGameFrame", "avatar actions are not asked for and a late figure stays unworn")


## [param p_net] is null offline: the action plays locally and goes nowhere.
func attach(p_net: GSNetManager, p_input: Object, p_figure_fn: Callable) -> void:
	net = p_net
	input = p_input
	figure_fn = p_figure_fn
	_told_enabled = -1
	input.connect(&"action_requested", _on_requested)
	if net != null:
		connect_net(net)


## The net half of [method attach], for a client attached before its netcode existed:
## [method GSGameAvatarActionMessage.register] calls it. Call once per manager, after the types are registered.
func connect_net(p_net: GSNetManager) -> void:
	net = p_net
	var on := net.messages.on(GSGameAvatarActionMessage.NAME, _on_message)
	_online = on.ok
	if not on.ok:
		GSLog.warn(CHANNEL, "type not registered before the seal; actions stay local",
			{"why": on.error.message})
	var _l := net.messages.on(GSGameAvatarLoadoutMessage.NAME, _on_loadout)
	var _p := net.messages.on(GSGameAvatarActionMessage.PeerMessage.NAME, _on_peer)
	var _m := net.messages.on(GSGameAvatarActionMessage.ModelMessage.NAME, _on_model)
	if _online and net.messages.type_names().has(String(GSGameAvatarLoadoutAsk.NAME)):
		_ask_tries = 5
		_ask_gap = 1.0
		_ask_wait = 0.0
		# A send seals the registry, and the types a game registers after these would be refused: wait for the seal.
		if net.messages.is_sealed():
			_ask()


## Puts the actions the player equipped on the site on the keys, now and at each sign-in, read with
## [param auth] (`get_app`, GameSpice Auth's GSAuthClient). [param server_fn] returns the server's id, 0
## for none. Signed out, or when the read fails, the keys stay as they are (the starter set).
func follow_account(auth: Object, server_fn: Callable = Callable()) -> void:
	if auth == null or not is_instance_valid(auth) or not auth.has_method(&"get_app"):
		return
	_account = auth
	_server_fn = server_fn
	if auth.has_signal(&"signed_in") and not auth.is_connected(&"signed_in", _on_signed_in):
		var _c := auth.connect(&"signed_in", _on_signed_in)
	var _r: bool = await read_own()


func _on_signed_in(_identity: Variant = null) -> void:
	var _r: bool = await read_own()


## Reads the signed-in player's equipped actions once; true when they are on the keys. What the server
## relayed for this player still decides which ones, the read only adds their names and files.
func read_own() -> bool:
	if _account == null or not is_instance_valid(_account) or (_account.has_method(&"is_signed_in") and not bool(_account.call(&"is_signed_in"))):
		return false
	var id := int(_server_fn.call()) if _server_fn.is_valid() else 0
	var res: GSResult = await _account.call(&"get_app", OWN_AVATAR_PATH, {"server": id} if id > 0 else {})
	var rows: Variant = (res.value as Dictionary).get("actions") if res.ok and res.value is Dictionary else null
	if not rows is Dictionary:
		GSLog.debug(CHANNEL, "own actions not read; keys unchanged", {"why": res.error.message if not res.ok else "no actions in the answer"})
		return false
	if input == null or not is_instance_valid(input) or not _set_actions(rows):
		return false
	if _live_net() != null and loadouts.has(net.local_peer_id):
		var _a := apply_to_input(loadouts[net.local_peer_id])
	_own.clear()
	for list: Variant in (rows as Dictionary).values():
		for row: Variant in (list if list is Array else []):
			if row is Dictionary and row.get("contentId") is String and row.get("clip") is String:
				_own[row["contentId"]] = {"id": row["contentId"], "clip": row["clip"], "loop": row.get("loop") == true}
				var _f := fetch_clip(_own[row["contentId"]])
	return true


func _exit_tree() -> void:
	for scene: Variant in _scenes.values():
		if scene is Node and is_instance_valid(scene):
			(scene as Node).free()
	_scenes.clear()


## [member net], or null offline and once its owner has freed it: this never owns the manager, and
## may be handed one by [method GSGameAvatarActionMessage.register] that another client's teardown frees.
# hot-script: rules once per action, clip or figure that appears, never per tick
func _live_net() -> GSNetManager:
	if is_instance_valid(net):
		return net
	net = null
	_online = false
	_ask_tries = 0
	return null


# native-twin: GSSimGameFrame.actions
func _process(delta: float) -> void:
	if _frame != null:
		_frame.actions(self, delta)


## Called once a second while anything is worn or waited for.
func _wear_again() -> void:
	for peer: int in models.ids.keys():
		var _m := wear_model(peer)
	for peer: int in worn:
		var _w := wear(peer)
	for peer: int in _waiting.keys():
		_play_waiting(peer)


## Asks the server for every loadout: the ones told at the join reached no handler if this attached late.
func _ask() -> void:
	_ask_tries -= 1
	_ask_wait = _ask_gap
	_ask_gap *= 2.0
	var sent := net.send(GSGameAvatarLoadoutAsk.new())
	if not sent.ok:
		GSLog.debug(CHANNEL, "loadout ask not sent", {"why": sent.error.message})


func _on_requested(entry: Dictionary) -> void:
	var id := String(entry.get("id", ""))
	var loop := bool(entry.get("loop", false))
	_play(net.local_peer_id if _live_net() != null else 0, id, loop, 0.0)
	if not _online:
		return
	var request := GSGameAvatarActionMessage.new()
	request.id = id
	request.loop = loop
	var sent := net.send(request)
	if not sent.ok:
		GSLog.debug(CHANNEL, "request not sent", {"why": sent.error.message})


func _on_message(message: GSNetMessage) -> void:
	var m := message as GSGameAvatarActionMessage
	if m == null or m.actor == net.local_peer_id:
		return
	var late := maxi(0, net.clock.tick - m.start_tick)
	_play(m.actor, m.id, m.loop, float(late) / float(maxi(1, net.clock.tick_rate)))


func _on_peer(message: GSNetMessage) -> void:
	var m := message as GSGameAvatarActionMessage.PeerMessage
	if m == null:
		return
	if m.userid > 0:
		userids[m.actor] = m.userid
		_keys[m.actor] = StringName("u%d" % m.userid)
		_learn(m.actor)
		return
	var _u := userids.erase(m.actor)
	var _q := _waiting.erase(m.actor)
	models.forget(m.actor)
	var _wo := _worn_on.erase(m.actor)
	var _we := _wearers.erase(m.actor)
	_learn(m.actor)


func _on_model(message: GSNetMessage) -> void:
	var m := message as GSGameAvatarActionMessage.ModelMessage
	if m == null:
		return
	models.told(m.actor, m.id)
	var _w := wear_model(m.actor)


## Draws [param peer_id]'s uploaded avatar on their figure, once per figure; a figure not drawn yet or a file
## still on its way is tried again later. True when there is nothing left to do.
# hot-script: rules once per action, clip or figure that appears, never per tick
func wear_model(peer_id: int) -> bool:
	if userids.has(peer_id):
		_learn(peer_id)
	var figure: Object = figure_fn.call(peer_id) if figure_fn.is_valid() else null
	return models.wear(peer_id, figure, _scenes, fetch_clip)


## A game's [member figure_fn] maps peer to player through its bridge (`player_for_peer` or `key_of_peer`),
## whose map add_player fills on the server only; a client's is filled here from [member userids].
## A bridge with `learn_peer(peer, userid)` does it itself (userid 0: forget).
# hot-script: rules once per action, clip or figure that appears, never per tick
func _learn(peer_id: int) -> void:
	if _live_net() == null or net.is_server or not figure_fn.is_valid():
		return
	var owner := figure_fn.get_object()
	var found: Variant = owner.get(&"bridge") if owner != null else null  # perf-lint: allow dynamic_call the figure's owner is duck-typed; once a lookup
	if not (found is Object and is_instance_valid(found)):
		return
	var bridge: Object = found
	var userid: int = userids.get(peer_id, 0)
	if bridge.has_method(&"learn_peer"):  # perf-lint: allow dynamic_call duck-typed bridge
		bridge.call(&"learn_peer", peer_id, userid)  # perf-lint: allow dynamic_call duck-typed bridge
		return
	var keyed: bool = bridge.has_method(&"key_of_peer")  # perf-lint: allow dynamic_call duck-typed bridge
	if not keyed and not bridge.has_method(&"player_for_peer"):  # perf-lint: allow dynamic_call duck-typed bridge
		return
	var map: Variant = bridge.get(&"_key_of_peer") if keyed else null  # perf-lint: allow dynamic_call duck-typed bridge
	if not map is Dictionary:
		map = bridge.get(&"_player_of_peer")  # perf-lint: allow dynamic_call duck-typed bridge
	if not map is Dictionary:
		return
	var table: Dictionary = map
	if table.has(peer_id) and not (_seeded.has(peer_id) and table[peer_id] == _seeded[peer_id]):
		return
	if userid <= 0:
		var _t := table.erase(peer_id)
		var _s := _seeded.erase(peer_id)
		return
	var value: Variant = userid
	if keyed:
		value = bridge.call(&"session_key", userid) if bridge.has_method(&"session_key") else _keys[peer_id]  # perf-lint: allow dynamic_call duck-typed bridge
	table[peer_id] = value
	_seeded[peer_id] = value


func _on_loadout(message: GSNetMessage) -> void:
	var m := message as GSGameAvatarLoadoutMessage
	if m == null:
		return
	# An answer starts with who is who. Without that this is only a broadcast (often our own read), and what
	# the server told before this attached is still missing: other players' hats and emotes.
	if userids.has(net.local_peer_id):
		_ask_tries = 0
	if m.wearables.is_empty():
		var _x := worn.erase(m.actor)
	else:
		worn[m.actor] = m.wearables
		_worn_on.erase(m.actor)
	var _w := wear(m.actor)
	if m.entries.is_empty():
		var _e := loadouts.erase(m.actor)
		return
	loadouts[m.actor] = m.entries
	if net != null and m.actor == net.local_peer_id:
		apply_to_input(m.entries)
	for e: Dictionary in m.entries:
		if String(e.get("clip", "")) != "":
			fetch_clip(e)
	_play_waiting(m.actor)


## Makes the local keys play what the server says is equipped, keeping the rows [member input] has
## for an id so their names and urls survive; otherwise a re-equip or a failed read leaves the keys
## different from what the server accepts.
# hot-script: rules once per action, clip or figure that appears, never per tick
func apply_to_input(entries: Array) -> bool:
	if input == null or not input.get(&"actions") is Object:
		return false
	var current: Object = input.get(&"actions")
	_flags.clear()
	return _set_actions(GSGameAvatarActionSupport.input_rows(entries, current, url_fn, _flags))


# hot-script: rules once per action, clip or figure that appears, never per tick
func _set_actions(rows: Dictionary) -> bool:
	var read: Variant = null
	if actions_fn.is_valid():
		read = actions_fn.call(rows)
	else:
		var script := GSGameAvatarActionSupport.script("res://addons/gs_user_avatar/actions/gs_avatar_actions.gd")
		read = script.call(&"from_backbone", rows) if script != null else null
	if read is GSResult and (read as GSResult).ok:
		input.set(&"actions", (read as GSResult).value)
		return true
	return false


## Fetches an uploaded entry's clip once, in the background. False when it is kept, on its way,
## or cannot be (no [member content_fn], or [member max_scenes] all in use).
# hot-script: rules once per action, clip or figure that appears, never per tick
func fetch_clip(entry: Dictionary) -> bool:
	var id := String(entry.get("id", ""))
	if id == "" or _scenes.has(id) or _fetching.has(id) or not content_fn.is_valid():
		return false
	if not _make_room(id):
		GSLog.debug(CHANNEL, "clip cap reached", {"id": id})
		return false
	_fetching[id] = true
	_fetch_clip(entry)
	return true


## Whether [param id] may be fetched under [member max_scenes], freeing kept scenes when it is reached.
func _make_room(id: String) -> bool:
	if max_scenes <= 0 or _scenes.size() + _fetching.size() < max_scenes:
		return true
	if id.begins_with("wearable/"):
		return _fetching.size() < max_scenes  # its scene is not kept
	for kept: String in _scenes.keys():
		if not _in_use(kept):
			_drop_scene(kept)
	# All in use: a clip somebody plays now, or an avatar, goes before one that is only equipped.
	if id.begins_with("avatar/") or _waited_for(id):
		for kept: String in _scenes.keys():
			if _scenes.size() + _fetching.size() < max_scenes:
				break
			if not kept.begins_with("avatar/") and not _waited_for(kept):
				_drop_scene(kept)
	return _scenes.size() + _fetching.size() < max_scenes


## Somebody waits to play [param id].
func _waited_for(id: String) -> bool:
	for peer: int in _waiting:
		if _waiting[peer][0] == id:
			return true
	return false


## Somebody present waits for, wears or has equipped [param id].
func _in_use(id: String) -> bool:
	if _own.has(id) or _waited_for(id) or models.ids.values().has(id):
		return true
	for peer: int in loadouts:
		for e: Dictionary in loadouts[peer]:
			if e["id"] == id:
				return true
	return false


## Figures hold their own copies, so a kept scene can go at any time.
func _drop_scene(id: String) -> void:
	(_scenes[id] as Node).free()
	var _s := _scenes.erase(id)
	models.refetch(id)


func _fetch_clip(entry: Dictionary) -> void:
	var id := String(entry["id"])
	var res: Variant = await content_fn.call(entry)
	var _f := _fetching.erase(id)
	if _flags.has("placeholder") and _live_net() != null and loadouts.has(net.local_peer_id):
		var _a := apply_to_input(loadouts[net.local_peer_id])
	if res is GSResult and (res as GSResult).ok and (res as GSResult).value is Node3D:
		if id.begins_with("wearable/"):
			# The file is in the cache now; each figure builds its own copy from there.
			((res as GSResult).value as Node3D).free()
			for peer: int in worn:
				if (worn[peer] as PackedStringArray).has(id):
					var _o := _worn_on.erase(peer)
				var _w := wear(peer)
		else:
			_scenes[id] = (res as GSResult).value
			if id.begins_with("avatar/"):
				for peer: int in models.ids.keys():
					if models.ids[peer] == id:
						var _m := wear_model(peer)
			for peer: int in _waiting.keys():
				if _waiting[peer][0] == id:
					_play_waiting(peer)
	else:
		GSLog.debug(CHANNEL, "clip not fetched", {"id": id,
			"why": (res as GSResult).error.message if res is GSResult and not (res as GSResult).ok else "no scene"})


## The entry [param peer_id] has equipped under [param id], or empty. The local player's own read counts too.
func entry_of(peer_id: int, id: String) -> Dictionary:
	for e: Dictionary in loadouts.get(peer_id, []):
		if e["id"] == id:
			return e
	return _own.get(id, {}) if peer_id == (net.local_peer_id if _live_net() != null else 0) else {}


## Whether the clip for [param id] has arrived (always true for a built-in).
func has_clip(id: String) -> bool:
	return not id.contains("/") or _scenes.has(id)


## Plays what [param peer_id] waits for as far in as it would be by now; one that is over by then draws nothing.
# hot-script: rules once per action, clip or figure that appears, never per tick
func _play_waiting(peer_id: int) -> void:
	if not _waiting.has(peer_id):
		return
	var asked: Array = _waiting[peer_id]
	var waited := float(Time.get_ticks_msec() - int(asked[3])) / 1000.0
	if waited > WAIT_SEC:
		var _w := _waiting.erase(peer_id)
		return
	_play(peer_id, asked[0], asked[1], float(asked[2]) + waited)
	if _waiting.has(peer_id):
		_waiting[peer_id] = asked  # still not here: the wait counts from the first ask, or it would never end


# hot-script: rules once per action, clip or figure that appears, never per tick
func _play(peer_id: int, id: String, loop: bool, elapsed: float) -> void:
	var _w := _waiting.erase(peer_id)  # the newest action is the one to see
	if userids.has(peer_id):
		_learn(peer_id)  # a bridge rebuilt or cleared since it was told
	var figure: Object = figure_fn.call(peer_id) if figure_fn.is_valid() else null
	if figure == null or not is_instance_valid(figure) or not figure.has_method(&"play_action"):
		if loop and peer_id != (net.local_peer_id if _live_net() != null else 0):
			_waiting[peer_id] = [id, loop, elapsed, Time.get_ticks_msec()]
		return
	if loop and elapsed >= RETOLD_SEC and String(figure.get(&"action") if figure.get(&"action") is StringName else &"") == id:
		return
	if bool(figure.call(&"play_action", StringName(id), loop, elapsed)):
		return
	if not id.contains("/") or not figure.has_method(&"add_action_scene"):
		return
	var entry := entry_of(peer_id, id)
	if entry.is_empty() or not _scenes.has(id):
		_waiting[peer_id] = [id, loop, elapsed, Time.get_ticks_msec()]
		if String(entry.get("clip", "")) != "":
			var _f := fetch_clip(entry)
		return
	if String(entry.get("clip", "")) == "":
		return
	var added: Variant = figure.call(&"add_action_scene", StringName(id), _scenes[id], String(entry["clip"]), bool(entry["loop"]))
	if added is GSResult and (added as GSResult).ok:
		figure.call(&"play_action", StringName(id), loop, elapsed)
	else:
		GSLog.debug(CHANNEL, "clip not playable on this figure", {"id": id,
			"why": (added as GSResult).error.message if added is GSResult else "?"})


## Hangs [param peer_id]'s wearables on their figure's skeleton once per figure; a figure not drawn
## yet or a library not yet read is tried again later. Items are fetched through [member content_fn].
## True when something is hung, or nothing is to be.
# hot-script: rules once per action, clip or figure that appears, never per tick
func wear(peer_id: int) -> bool:
	var ids: PackedStringArray = worn.get(peer_id, PackedStringArray())
	if userids.has(peer_id):
		_learn(peer_id)
	var figure: Object = figure_fn.call(peer_id) if figure_fn.is_valid() else null
	if figure == null or not is_instance_valid(figure) or not figure.has_method(&"skeleton"):
		return false
	var skeleton: Skeleton3D = figure.call(&"skeleton")
	if skeleton == null:
		return false
	if _worn_on.get(peer_id) == [figure.get_instance_id(), ids]:
		return true
	var wearer: RefCounted = _wearers.get(peer_id)
	if ids.is_empty():
		if wearer != null:
			wearer.call(&"clear")
		_worn_on[peer_id] = [figure.get_instance_id(), ids]
		return true
	var rows := GSGameAvatarActionSupport.wear_rows(ids, wearable_row_fn, _wear_tried, fetch_clip)
	if rows.is_empty() or (rows.size() < ids.size() and GSGameAvatarActionSupport.any_fetching(ids, _fetching)):
		return false
	if wearer == null:
		wearer = GSGameAvatarActionSupport.new_wearer()
		if wearer == null:
			return false
		_wearers[peer_id] = wearer
	var res: GSResult = wearer.call(&"apply", skeleton, rows)
	if not res.ok:
		GSLog.debug(CHANNEL, "wearables not hung", {"peer": peer_id, "why": res.error.message})
		return false
	_worn_on[peer_id] = [figure.get_instance_id(), ids]
	return true

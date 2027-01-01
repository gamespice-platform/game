extends "selftest_base.gd"

## Avatar delivery sections of game_selftest.gd: the site id a bare module advertises, and the library read.

class BareModule extends Node:
	var console := GSConsole.new()

	func add_cvar(cvar_name: String, default_value: String, description: String = "", flags: int = 0) -> GSConVar:
		return console.cvar(cvar_name, default_value, description, flags)


## A module not on GSGameModule (it keeps its own console) must advertise the site id too.
func _check_bare_module() -> void:
	var bare := BareModule.new()
	add_child(bare)
	var bare_net := GSNetManager.new()
	bare_net.is_server = true
	bare_net.config_file = ""
	var _s := bare_net.setup()
	add_child(bare_net)
	var served := GSGameAvatarActionRelay.serve(bare_net, bare)
	var bare_cv := bare.console.find_cvar(GSGameAvatarContent.SERVER_CVAR)
	_check(served.ok and bare_cv != null and bare_cv.get_string() == "42" and bare_cv.has_flag(GSConVar.FLAG_REPLICATED),
		"a module not on GSGameModule advertises it through the relay", str(served.error))
	bare_net.free()
	bare.free()


class SlowLibrary extends GSHttp:
	var reads := 0

	func get_json(_path: String, _headers: Dictionary = {}) -> GSResult:
		reads += 1
		for i in 3:
			await get_tree().process_frame
		return GSResult.success({"wearables": [{"contentId": "wearable/3/1", "url": "ftp://x/3"}, {"contentId": "wearable/4/2", "url": "ftp://x/4"}]})


## A join asks for every clip and wearable in one frame: none may lose to the read the first one started.
func _test_avatar_library_race() -> void:
	_section("avatar library: clips asked for together share one read")
	if not GSGameAvatarContent.available():
		_done()
		return
	var http := SlowLibrary.new()
	add_child(http)
	var library := {}
	var why := {}
	for id: String in ["wearable/3/1", "wearable/4/2"]:
		var ask := func(content_id: String) -> void:
			var res: GSResult = await GSGameAvatarContent.fetch_clip(self, http, "https://site.test", 12, {"id": content_id}, library)
			why[content_id] = res.error.message
		ask.call(id)
	for i in 8:
		await get_tree().process_frame
	_check(http.reads == 1, "the library is read once", str(http.reads))
	_check(why.size() == 2 and not str(why).contains("does not list"), "both reach their own download", str(why))
	http.queue_free()

	# A row known before its file is kept must be fetched, not hung empty and forgotten.
	var asked := []
	var rows := GSGameAvatarActionSupport.wear_rows(PackedStringArray(["wearable/3/1"]),
		func(id: String) -> Dictionary: return {"contentId": id, "size": 4, "sha256": "0".repeat(64)}, {},
		func(entry: Dictionary) -> bool:
			asked.append(entry["id"])
			return true)
	_check(rows.is_empty() and asked == ["wearable/3/1"], "a listed wearable with no file is fetched before it is hung", str(asked))
	_done()


class FakeActionInput extends Node:
	signal action_requested(entry: Dictionary)
	var enabled := true
	var actions: Object = RefCounted.new()


## Asks for the loadouts repeat until the server has said who this client is: a broadcast alone is not an answer.
func _check_asks(client: GSGameAvatarActionClient, asks: Array, deliver: Callable, lm: GSGameAvatarLoadoutMessage) -> void:
	_check(asks.size() == 1, "attaching asks the server for the loadouts it may have missed", str(asks.size()))
	client.step_frame(1.1)
	_check(asks.size() == 2, "and asks again while none has come")
	deliver.call(lm)
	client.step_frame(10.0)
	_check(asks.size() == 3, "a broadcast before it was told who is who is not an answer", str(asks.size()))
	var me := GSGameAvatarActionMessage.PeerMessage.new()
	me.actor = 4
	me.userid = 2
	deliver.call(me)
	deliver.call(lm)
	client.step_frame(10.0)
	_check(asks.size() == 3, "and it stops once one is answered", str(asks.size()))


## The client writes the input's enabled only when blocked_fn's answer changes.
func _check_blocked_input(client: GSGameAvatarActionClient, input: FakeActionInput) -> void:
	var blocked := [true]
	client.blocked_fn = func() -> bool: return blocked[0]
	client.step_frame(0.01)
	var off := not input.enabled
	blocked[0] = false
	client.step_frame(0.01)
	var on := input.enabled
	input.enabled = false
	client.step_frame(0.01)
	var kept := not input.enabled
	blocked[0] = true
	client.step_frame(0.01)
	blocked[0] = false
	client.step_frame(0.01)
	_check(off and on and kept and input.enabled, "the input follows blocked_fn, written only when it changes")
	client.blocked_fn = Callable()


class ByIdLibrary extends GSHttp:
	var paths := []

	func get_json(path: String, _headers: Dictionary = {}) -> GSResult:
		paths.append(path)
		await get_tree().process_frame
		if path.contains("&ids="):
			return GSResult.success({"avatars": [{"contentId": "avatar/5/1", "url": "ftp://x/5"}]})
		return GSResult.success({"avatars": []})


class FakeWornFigure extends RefCounted:
	var worn := []
	var cleared := 0
	var refuse := false

	func wear_model(scene: Node3D) -> GSResult:
		worn.append(String(scene.name))
		scene.free()
		return GSResult.fail(GSError.CODE_INVALID, "no rig") if refuse else GSResult.success(true)

	func clear_model() -> void:
		cleared += 1


## An uploaded avatar: read by the server, told to each player once, drawn by the client on the wearer's figure.
func _test_avatar_models() -> void:
	_section("avatar models: relayed by the server, worn by the figure")
	const ModelMessage := GSGameAvatarActionMessage.ModelMessage
	var row := {"MODEL": {"contentId": "avatar/5/1", "fileUrl": "https://cdn.test/a.glb"}}
	_check(GSGameAvatarLoadouts.parse_model(row) == "avatar/5/1", "the read's model is its content id")
	_check(GSGameAvatarLoadouts.parse_model({"MODEL": {"contentId": "avatar/../1"}}) == "" and GSGameAvatarLoadouts.parse_model({"MODEL": null}) == ""
		and GSGameAvatarLoadouts.parse_model("junk") == "", "a malformed or missing one is the stock figure")

	var server := _model_net(true, 0)
	var client_net := _model_net(false, 4)
	add_child(client_net)
	var sent := []
	server.send_fn = func(peer: int, payload: PackedByteArray, _d: int) -> void:
		var r: GSResult = client_net.messages.decode(GSNetReader.new(payload), 1, false)
		if r.ok and r.value is ModelMessage:
			sent.append([peer, r.value.actor, r.value.id])
	var lo := GSGameAvatarLoadouts.new()
	add_child(lo)
	lo.net = server
	lo._peers = {5: {}, 6: {}}
	lo._adopt_model(5, "avatar/5/1")
	lo._adopt_model(5, "avatar/5/1")
	_check(sent == [[5, 5, "avatar/5/1"], [6, 5, "avatar/5/1"]] and lo.model_of(5) == "avatar/5/1", "every player in is told once, the wearer too", str(sent))
	sent.clear()
	lo._send_model(5, 7)
	_check(sent == [[7, 5, "avatar/5/1"]], "a late joiner can be told alone", str(sent))
	sent.clear()
	lo._adopt_model(5, "")
	_check(sent == [[5, 5, ""], [6, 5, ""]] and lo.model_of(5) == "", "taking it off is told too", str(sent))
	var forged := ModelMessage.new()
	forged.actor = 6
	forged.id = "avatar/5/1"
	var fw := GSNetWriter.new()
	var _enc: GSResult = client_net.messages.encode(forged, fw)
	_check(not server.messages.decode(GSNetReader.new(fw.to_bytes()), 6, true).ok, "a client cannot send one")
	forged.id = "https://evil.test/a.glb"
	_check(not forged.validate().ok, "nor can a server name a file")

	await _models_on_a_client(client_net)
	await _scenes_make_room(client_net)
	await _model_asked_by_id()
	lo.free()
	server.free()
	client_net.free()
	_done()


func _model_net(server: bool, peer: int) -> GSNetManager:
	var n := GSNetManager.new()
	n.is_server = server
	n.local_peer_id = peer
	n.config_file = ""
	var _s := n.setup()
	var _r := GSGameAvatarActionMessage.register(n)
	n.messages.seal()
	return n


func _models_on_a_client(net: GSNetManager) -> void:
	const ModelMessage := GSGameAvatarActionMessage.ModelMessage
	var figures := {}
	var fetched := []
	var client := GSGameAvatarActionClient.new()
	add_child(client)
	client.content_fn = func(entry: Dictionary) -> GSResult:
		fetched.append(entry["id"])
		await get_tree().process_frame
		var scene := Node3D.new()
		scene.name = "Uploaded"
		return GSResult.success(scene)
	var input := FakeModelInput.new()
	add_child(input)
	client.attach(net, input, func(peer: int) -> Object: return figures.get(peer))
	var m := ModelMessage.new()
	m.actor = 5
	m.id = "avatar/5/1"
	net.messages.dispatch(m)
	_check(fetched.is_empty(), "nothing is fetched before the figure is drawn")
	var fig := FakeWornFigure.new()
	figures[5] = fig
	client.step_frame(5.0)
	for i in 3:
		await get_tree().process_frame
	client.step_frame(5.0)
	_check(fetched == ["avatar/5/1"] and fig.worn.size() == 1, "the model is fetched once and worn once", "%s %s" % [fetched, fig.worn])
	var next := FakeWornFigure.new()
	next.refuse = true
	figures[5] = next
	client.step_frame(5.0)
	client.step_frame(5.0)
	_check(next.worn.size() == 1 and next.cleared == 1 and fetched.size() == 1, "a new figure is dressed from the kept scene, and a refused rig is not retried")
	m.id = ""
	net.messages.dispatch(m)
	_check(next.cleared == 2 and client.models.ids.is_empty(), "taking it off gives the stock figure back")
	client.free()
	input.free()


## A full client frees what nobody present uses, so a long match keeps drawing new clips and avatars.
func _scenes_make_room(net: GSNetManager) -> void:
	var client := GSGameAvatarActionClient.new()
	add_child(client)
	client.max_scenes = 2
	client.content_fn = func(_entry: Dictionary) -> GSResult:
		await get_tree().process_frame
		return GSResult.success(Node3D.new())
	var input := FakeModelInput.new()
	add_child(input)
	client.attach(net, input, func(_peer: int) -> Object: return null)
	client.loadouts[5] = [{"id": "action/1/1", "clip": "a", "loop": false}, {"id": "action/2/1", "clip": "a", "loop": false}]
	for id: String in ["action/1/1", "action/2/1"]:
		var _f := client.fetch_clip({"id": id})
	for i in 3:
		await get_tree().process_frame
	_check(not client.fetch_clip({"id": "action/3/1"}) and client.has_clip("action/1/1") and client.has_clip("action/2/1"),
		"a clip that is only equipped does not push out one in use")
	_check(client.fetch_clip({"id": "wearable/9/1"}), "a wearable, whose scene is not kept, is still fetched")
	for i in 3:
		await get_tree().process_frame
	_check(client.fetch_clip({"id": "avatar/5/1"}), "an avatar to draw takes a clip's place")
	for i in 3:
		await get_tree().process_frame
	client.models.told(5, "avatar/5/1")
	client.loadouts.clear()
	_check(client.fetch_clip({"id": "action/3/1"}) and client.has_clip("avatar/5/1") and client._scenes.size() == 1,
		"once a player left, their clips are freed and a worn avatar stays", str(client._scenes.keys()))
	for i in 3:
		await get_tree().process_frame
	client.free()
	input.free()


class FakeModelInput extends Node:
	signal action_requested(entry: Dictionary)
	var enabled := true
	var actions: Object = RefCounted.new()


class IndexByContentId extends RefCounted:
	static func index_library(doc: Variant) -> Dictionary:
		var out := {}
		for r: Dictionary in doc.get("avatars", []):
			out[r["contentId"]] = r
		return out


## The library lists adopted items only; a player's own upload is asked for by its id.
func _model_asked_by_id() -> void:
	var http := ByIdLibrary.new()
	add_child(http)
	var row: Dictionary = await GSGameAvatarContent._unlisted_row(self, http, "https://site.test/", 12, "avatar/5/1", IndexByContentId)
	_check(http.paths == ["https://site.test/api/avatar/v1/library?server=12&ids=avatar%2F5%2F1"], "an unlisted upload is asked for by id", str(http.paths))
	_check(row.get("url") == "ftp://x/5", "and its row comes back", str(row))
	http.queue_free()


## The actions told to [param to] alone, as [actor, id, start tick].
func _actions_told(module: GSGameModule, sent: Array, to: int) -> Array:
	var out := []
	for s: Array in sent:
		var read: GSResult = module.net.messages.decode(GSNetReader.new(s[1]), 1, false)
		if s[0] == to and read.ok and read.value is GSGameAvatarActionMessage:
			out.append([read.value.actor, read.value.id, read.value.start_tick])
	return out


## Somebody already sitting or dancing is told to a late joiner, until they move, do something else or leave.
func _late_joiner_sees_loops(module: GSGameModule, relay: GSGameAvatarActionRelay, lo: GSGameAvatarLoadouts, sent: Array, ask: Callable) -> void:
	var at := {6: Vector3(1, 0, 1)}
	relay.position_fn = func(peer: int) -> Variant: return at.get(peer)
	var join := func(peer: int) -> Array:
		sent.clear()
		lo.add_peer(peer)
		var told := _actions_told(module, sent, peer)
		lo.remove_peer(peer)
		return told
	var _d: int = ask.call(6, "sit")
	var began := module.net.clock.tick
	_check(join.call(20) == [[6, "sit", began]], "a late joiner is told who is sitting, and since when")
	sent.clear()
	relay.tell_playing(6)
	_check(sent.is_empty(), "a player is not told their own")
	at[6] = Vector3(3, 0, 1)
	lo.step_frame(1.0)
	at[6] = Vector3(1, 0, 1)
	_check(join.call(20).is_empty(), "somebody who walked off and came back is standing")
	_d = ask.call(6, "dance")
	_d = ask.call(6, "wave")
	_check(join.call(20).is_empty(), "a one-shot ends the loop, and is not told late itself")
	_d = ask.call(6, "dance")
	relay.forget(6)
	_check(join.call(20).is_empty(), "a leaver's is forgotten")
	at.clear()
	_d = ask.call(6, "dance")
	_check(join.call(20).is_empty(), "with no known position nothing is claimed")
	relay.position_fn = Callable()


## A joiner is told of a dance before the dancer is drawn: it plays once the figure is there; a one-shot is over by then.
func _loop_waits_for_figure(client: GSGameAvatarActionClient, figures: Dictionary, deliver: Callable, two: Array) -> void:
	var act := GSGameAvatarActionMessage.new()
	for peer: int in [11, 12]:
		act.actor = peer
		act.id = "dance" if peer == 11 else "wave"
		act.loop = peer == 11
		deliver.call(act)
	client.step_frame(2.0)
	var asked_at: int = client._waiting[11][3] if client._waiting.has(11) else -1
	client.step_frame(2.0)
	_check(asked_at >= 0 and client._waiting.has(11) and client._waiting[11][3] == asked_at, "the wait counts from the first ask")
	figures[11] = two[0]
	figures[12] = two[1]
	client.step_frame(2.0)
	client.step_frame(2.0)
	_check(figures[11].played.size() == 1 and figures[11].played[0][0] == "dance", "a loop told before its figure exists plays once it does", str(figures[11].played))
	_check(figures[12].played.is_empty(), "a one-shot does not")
	figures[11].action = &"dance"
	client._play(11, "dance", true, 5.0)
	_check(figures[11].played.size() == 1, "one told again while it plays is not restarted")


## A game registers its other types after the avatar ones: the first ask may not seal the registry before them.
func _ask_leaves_registry_open(client: GSGameAvatarActionClient) -> void:
	var net := GSNetManager.new()
	net.is_server = false
	net.local_peer_id = 5
	net.config_file = ""
	var _s := net.setup()
	var _r := GSGameAvatarActionMessage.register(net)
	client.connect_net(net)
	client.step_frame(0.1)
	var later := GSGameWorkbenchMessage.register(net)
	_check(later.ok and client._ask_tries == 5, "a type registered after the avatar actions is not refused", str(later.error))
	net.messages.seal()
	client.step_frame(0.1)
	_check(client._ask_tries == 4, "and the ask goes out once the registry is sealed", str(client._ask_tries))
	net.free()

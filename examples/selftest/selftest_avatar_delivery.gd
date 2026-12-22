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

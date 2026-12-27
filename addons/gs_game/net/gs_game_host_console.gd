extends RefCounted
## The `bot_*` settings and commands at a hosted solo's console ([GSGameSimHost]): the game that reads them runs in the
## server child, so a typed line is run there and its reply printed here. Preloaded, never named.

const BRIDGE := "res://addons/gs_console/core/gs_console_bridge.gd"

var host: GSGameSimHost = null
var console: Object = null
## The bridge that holds this object as its source target. Weak: a strong reference back is a cycle that outlives
## the console.
var bridge: WeakRef = null
var _names := PackedStringArray()


## Adds the source to [param to_console] (a GameSpice Console controller). Null without the console addon.
static func add(to_console: Object, to_host: GSGameSimHost) -> RefCounted:
	if to_console == null or to_host == null or not ResourceLoader.exists(BRIDGE):
		return null
	var me: Variant = (load("res://addons/gs_game/net/gs_game_host_console.gd") as GDScript).new()
	me.host = to_host
	me.console = to_console
	var source: Object = (load(BRIDGE) as GDScript).call(&"wrap", me, "host")
	me.bridge = weakref(source)
	to_console.call(&"add_source", source)
	me._fetch_names()
	return me


## The source claims only these: without a `names` method a bridge would claim every line.
func names() -> PackedStringArray:
	return _names


func execute(line: String) -> GSResult:
	_run(line)
	return GSResult.success("")


func _fetch_names() -> void:
	var got: GSResult = await host.call_server("names")
	if not got.ok:
		GSLog.warn(GSGameSimHost.CHANNEL, "no server settings at the console", {"why": got.error.message})
		return
	_names = PackedStringArray(got.value as Array)
	var source: Object = bridge.get_ref() as Object
	if source != null:
		source.call(&"invalidate")


func _run(line: String) -> void:
	var got: GSResult = await host.call_server("line", {"line": line})
	if console == null or not is_instance_valid(console):
		return
	if not got.ok:
		console.call(&"print_line", got.error.message)
		return
	for text: Variant in got.value as Array:
		console.call(&"print_line", str(text))

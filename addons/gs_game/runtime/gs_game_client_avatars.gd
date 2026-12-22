class_name GSGameClientAvatars
extends RefCounted

## What [GSGameClient] does for avatar actions and the files a server advertises; the client keeps the state.

const CHANNEL := "game.client"
## The node service a client is published under once it knows its figures, so an addon can find a player's figure.
const SERVICE := &"gs_game_client"
const FIGURE_META := &"gs_game_figure_fn"


static func prepare_content(c: Node, rules: Dictionary, base_url: String, server_id: int, http: GSHttp = null) -> GSResult:
	var ids := GSGameAvatarContent.ids_from_rules(rules)
	if server_id <= 0:
		server_id = GSGameAvatarContent.server_id_from_rules(rules)
	c.avatar_site_url = base_url
	c.avatar_server_id = server_id
	var kept := []
	var res: GSResult = await GSGameAvatarContent.prepare(c, ids, base_url, server_id, c.gate, http, kept)
	if not kept.is_empty():
		c.avatar_fetcher = kept[0]
	if not res.ok:
		GSLog.warn(CHANNEL, "avatar content not ready; not connecting", {"why": res.error.message})
	return res


## Without [param backbone_actions] the keys start on the starter set and follow the signed-in player's own equipped actions, see [method GSGameAvatarActionClient.follow_account].
static func add_actions(c: Node, net: GSNetManager, figure_fn: Callable, backbone_actions: Variant = null) -> GSResult:
	publish_figures(c, figure_fn)
	var path := "res://addons/gs_user_avatar/actions/gs_avatar_action_input.gd"
	if not ResourceLoader.exists(path):
		return GSResult.fail(GSError.CODE_UNSUPPORTED, "gs-user-avatar is not in this build.")
	var script := load(path) as GDScript
	script.call(&"ensure_actions")
	var input: Node = script.new()
	if backbone_actions != null:
		var read: GSResult = (load("res://addons/gs_user_avatar/actions/gs_avatar_actions.gd") as GDScript).call(&"from_backbone", backbone_actions)
		if read.ok:
			input.set(&"actions", read.value)
		else:
			GSLog.warn(CHANNEL, "avatar actions unreadable; starter set", {"why": read.error.message})
	c.add_child(input)
	var client := GSGameAvatarActionClient.new()
	c.avatar_actions = client
	client.blocked_fn = c.is_input_blocked
	client.content_fn = func(entry: Dictionary) -> GSResult:
		return await GSGameAvatarContent.fetch_clip(c, null, c.avatar_site(), c.avatar_server(), entry, c._avatar_library)
	client.url_fn = func(id: String) -> String:
		return String((c._avatar_library.get("rows", {}) as Dictionary).get(id, {}).get("url", ""))
	client.wearable_row_fn = func(id: String) -> Dictionary:
		return (c._avatar_library.get("rows", {}) as Dictionary).get(id, {})
	c.add_child(client)
	client.attach(net, input, figure_fn)
	if backbone_actions == null:
		client.follow_account(GSRegistry.get_service(&"gs_auth_client"), func() -> int: return server(c))
	if c.console != null and is_instance_valid(c.console) and ResourceLoader.exists(c.LOCAL_SCRIPT):
		var local: Object = (load(c.LOCAL_SCRIPT) as GDScript).new()
		input.call(&"register_console", local)
		c.console.call(&"add_source", local)
	return GSResult.success(client)


static func server(c: Node) -> int:
	if c.avatar_server_id > 0:
		return c.avatar_server_id
	var source: Object = c.link if c.link != null else GSRegistry.get_service(c.LINK_SERVICE)
	var cvars: Variant = source.get(&"replicated_cvars") if source != null and is_instance_valid(source) else null
	return GSGameAvatarContent.server_id_from_rules(cvars) if cvars is Dictionary else 0


static func read_actions(http: GSHttp, user_key: String, headers: Dictionary) -> GSResult:
	var path := "res://addons/gs_user_avatar/net/gs_avatar_sync.gd"
	if http == null or not ResourceLoader.exists(path):
		return GSResult.success(null)
	return await (load(path) as GDScript).call(&"fetch_actions", http, user_key, headers)


## Publishes [param c] as [constant SERVICE] with [param figure_fn] (peer id -> figure); add_avatar_actions does it.
static func publish_figures(c: Node, figure_fn: Callable) -> void:
	c.set_meta(FIGURE_META, figure_fn)
	GSRegistry.register(SERVICE, c)


## The figure of [param peer_id] in the published client, or null.
static func figure_of(peer_id: int) -> Node:
	var c: Object = GSRegistry.get_service(SERVICE)
	if c == null or not is_instance_valid(c) or not c.has_meta(FIGURE_META):
		return null
	var fn: Callable = c.get_meta(FIGURE_META)
	var figure: Variant = fn.call(peer_id) if fn.is_valid() else null
	return figure as Node if figure is Node and is_instance_valid(figure) else null

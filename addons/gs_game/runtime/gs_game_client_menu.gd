class_name GSGameClientMenu
extends RefCounted

## The board and map-vote wiring of [GSGameClient]'s adopted menu; the client keeps the state.


static func wire_board(c: Node) -> void:
	var board: Object = c.board
	if board == null:
		return
	if c.board_prepare_fn.is_valid() and not c._prepared_boards.has(board.get_instance_id()):
		c._prepared_boards.append(board.get_instance_id())
		c.board_prepare_fn.call(board)
	if not c.offline and c.link != null and c.link.has_signal(&"scoreboard_received") and board.has_method(&"feed_from"):
		board.call(&"feed_from", c.link)
	elif c.board_snapshot_fn.is_valid():
		board.set(&"source", c.board_snapshot_fn)


static func _hosted_change(with_mode: bool) -> Callable:
	var ask := func(id: StringName, mode: StringName) -> GSResult:
		var host := GSGameSimHost.live as GSGameSimHost
		if host == null:
			return GSResult.fail(GSError.CODE_STATE, "no server process is up")
		return await host.call_server("map", {"id": String(id), "mode": String(mode)})
	if with_mode:
		return func(id: StringName, mode: StringName = &"") -> GSResult: return await ask.call(id, mode)
	return func(id: StringName) -> GSResult: return await ask.call(id, &"")


## Hosted, the server process's rows: this process's mirror may load no catalogue, or only the map it was told of.
## [param local]'s until the first answer. Asked again on each opening, so the current map is the last answer's.
static func _hosted_rows(local: Callable) -> Callable:
	var cache: Array = []
	var ask := func() -> void:
		var host := GSGameSimHost.live as GSGameSimHost
		if host == null:
			return
		var got: GSResult = await host.call_server("rows")
		if got.ok:
			cache.assign(got.value as Array)
	ask.call()
	return func() -> Array:
		ask.call()
		return local.call() if cache.is_empty() else cache.duplicate()


static func wire_maps(c: Node) -> void:
	var owner: Object = c.settings if c.settings != null and c.settings.has_method(&"use_maps") else c.menu
	if not (c.maps_rows_fn.is_valid() and c.maps_change_fn.is_valid() and owner != null \
			and owner.has_method(&"use_maps")):
		return
	var rows: Callable = c.maps_rows_fn
	var change: Callable = c.maps_change_fn
	# Solo, the list also has the pack maps not downloaded yet; connected, the server owns the list.
	var solo: bool = c.offline or c.own_host
	if solo:
		var listed: Callable = _hosted_rows(c.maps_rows_fn) if c.own_host else c.maps_rows_fn
		rows = GSGameMapPacks.menu_rows(listed)
		# Hosted, the game that changes the map is the server process's, not this one's copy.
		var to: Callable = _hosted_change(c.maps_change_fn.get_argument_count() >= 2) if c.own_host else c.maps_change_fn
		change = GSGameMapPacks.menu_change(listed, to, func(text: String) -> void:
			if c.menu != null and is_instance_valid(c.menu) and c.menu.has_method(&"toast"):
				c.menu.call(&"toast", text), c.own_host)
	var made: Variant = owner.call(&"use_maps", rows, change)
	c.maps = made if made is Object else null
	if c.maps == null:
		return
	if c.maps_title != "":
		c.maps.set(&"title", c.maps_title)
	if c.maps_noun != "":
		c.maps.set(&"noun", c.maps_noun)
	# Played offline beside a link (--offline) there is no server to ask; hosted, the change goes to it directly.
	if solo:
		c.maps.set(&"link_service", &"")
	elif c.local_link:
		# A local server this process did not spawn: it offers what it has mounted, and the rest are ours to download.
		GSGameMapPacks.wire_hosted_menu(c.maps, func(text: String) -> void:
			if c.menu != null and is_instance_valid(c.menu) and c.menu.has_method(&"toast"):
				c.menu.call(&"toast", text))


static func connect_state(c: Node) -> void:
	var settings: Node = c.settings
	if settings != null and settings.has_signal(&"menu_state_changed") \
			and not settings.is_connected(&"menu_state_changed", c._on_menu_state):
		settings.connect(&"menu_state_changed", c._on_menu_state)
	var menu: Object = c.menu
	if menu == null or not menu.has_signal(&"overlays_changed"):
		return
	if menu == c._settings_menu() and settings != null and settings.has_signal(&"menu_state_changed"):
		return
	if not menu.is_connected(&"overlays_changed", c._on_menu_state):
		menu.connect(&"overlays_changed", c._on_menu_state)
		c._wired_menu = menu
		c._wired_signal = &"overlays_changed"


static func unwire(c: Node) -> void:
	var old: Object = c.menu
	if old == null or not is_instance_valid(old):
		c._wired_menu = null
		return
	if old.has_signal(&"overlays_changed") and old.is_connected(&"overlays_changed", c._on_menu_state):
		old.disconnect(&"overlays_changed", c._on_menu_state)
	c._wired_menu = null
	c._wired_signal = &""
	if &"busy" in old:
		old.set(&"busy", Callable())
	if c.hud != null and is_instance_valid(c.hud) and old.has_method(&"unfollow_hud"):
		old.call(&"unfollow_hud", c.hud)
	c._menu_open = false


static func is_open(c: Node) -> bool:
	var settings: Node = c.settings
	var menu: Object = c.menu
	if settings != null and is_instance_valid(settings):
		if c._settings_probe_of != settings:
			c._settings_probe_of = settings
			c._settings_probe = Callable(settings, &"is_open") if settings.has_method(&"is_open") else Callable()
		if c._settings_probe.is_valid():
			if bool(c._settings_probe.call()):
				return true
			var own: Object = c._settings_menu()
			if menu != null and menu != own and is_instance_valid(menu):
				return _menu_answer(c, menu, false)
			return false
	# A menu adopted without settings: its own answer, else what its signal last said.
	if settings == null and menu != null and is_instance_valid(menu):
		return _menu_answer(c, menu, c._menu_open)
	return c._menu_open


static func _menu_answer(c: Node, menu: Object, fallback: bool) -> bool:
	if c._menu_probe_of != menu:
		c._menu_probe_of = menu
		c._menu_probe = Callable()
		for method: StringName in [&"any_open", &"is_open"]:
			if menu.has_method(method):
				c._menu_probe = Callable(menu, method)
				break
	if c._menu_probe.is_valid():
		return bool(c._menu_probe.call())
	return fallback


static func ensure_scoreboard_action(c: Node) -> void:
	var action: StringName = c.scoreboard_action
	if action != c.SCOREBOARD_ACTION or InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var tab := InputEventKey.new()
	tab.physical_keycode = KEY_TAB
	InputMap.action_add_event(action, tab)

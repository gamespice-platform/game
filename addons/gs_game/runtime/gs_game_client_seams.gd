extends GSSimGameClientNode

## [GSGameClient]'s stateless half: the store and avatar-read entry points and the two pointer seams, none of which touch client state. Not used on its own.


# Two seams: a headless display server keeps no captured mode, so the suite overrides these.
func _pointer_captured() -> bool:
	return Input.mouse_mode == Input.MOUSE_MODE_CAPTURED


func _free_pointer() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


## Adds the site-store page (balance, what the player owns, Buy buttons) to the game's GameSpice Menu. It reads and buys with the player's own sign-in (the registry's `gs_auth_client`) and says so when nobody is signed in. [param player_key_fn] returns the player's key. Call after the menu is built.
func add_store_panel(game_menu: Object, player_key_fn: Callable) -> Object:
	return GSGameStorePanel.add_to_menu(game_menu, player_key_fn, Callable(), &"", func() -> int: return GSGameClientAvatars.server(self))


## Shows the items the player does not own in the loadout menu, greyed with a "Get in store" button, solo and connected. [param loadout_menu] is what GameSpice Menu's `use_loadout` returned; [param command_fn] returns the game's GameSpice Loadout command (null until the match exists); [param key_fn] the player's storage key. Call right after `use_loadout`.
func add_loadout_store(loadout_menu: Object, command_fn: Callable, key_fn: Callable) -> bool:
	return GSGameStoreEntitlements.wire_menu(loadout_menu, command_fn, key_fn)


## The equipped actions of [param user_key] with a server's credential. A game client needs no call: [method add_avatar_actions] reads the signed-in player's own.
func read_avatar_actions(http: GSHttp, user_key: String, headers: Dictionary = {}) -> GSResult:
	return await GSGameClientAvatars.read_actions(http, user_key, headers)

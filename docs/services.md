<p align="right"><a href="../README.md">← Back to README</a></p>

# GSGameServices, and the hooks

The second extraction: five services layers of 557 to 718 lines, differing in their channels, their rules and a voice range. The relay was identical in all five, comments included; so were the admission check, the peer fan-out, the punishment subject, and the ORDER, which is the part with a bug behind it.

## Moderation first

**Moderation is built first because it publishes `gs_mute_source`, and both routers look that name up when they START.** A chat router built first finds nothing, warns once, and then enforces no gag for the life of the server.

The website applies chat restrictions by account, so the relay's `gameId` for a signed-in sender is the account id (`GSGameServices.RelayAccounts`, wrapped round the backbone client). The router's key stays the session number: other clients are sent it and must not learn account ids, and a guest's line keeps it. A subclass that builds its own relay does not get this.

## Why it names none of the three addons it drives

**gs-chat, gs-voice and gs-moderation are NOT dependencies of this addon and must not become them.** A game with no chat is a legitimate game; a game with no voice is most of them. So each layer is loaded BY PATH and driven through `set()` and `call()`, exactly as this module loads gs-platform's, and a missing addon is a layer skipped with a line, not a server that will not boot. What a subclass hands back (channels, rules, a voice config) it may name freely, because a game that configures chat is a game that has gs-chat.

The cost is real: the base cannot type-check anything it builds. What protects it is that every property it sets is set in one place, and `game_selftest` runs the whole sequence in a project that has **none** of the three. The other half, a line actually crossing a wire and a gag actually silencing somebody, is asserted in mg-buses-from-hell's `examples/headless_net.tscn`.

## The live tools are a fourth layer, and the verbs are the subclass's

`GSGameServices` builds GameSpice Moderation's `GSModTools` straight after the manager (by path, like every layer here) and binds `GSModToolCommands` onto the server's console, so a subclass gets noclip, god, slay, bring and the rest by answering `_mod_abilities()` with a table of callables keyed by plain strings (`"noclip"`), which needs no GameSpice Moderation name either. `_mod_unsupported()` is the reasons for what it refuses, `_mod_can_teleport()` / `_mod_position()` / `_mod_teleport()` the teleport verbs, `_mod_configure_commands()` the last word on `alive_fn` and `team_fn`. The ids are the session userid as a string, and `_mod_session` resolves one.

`GSPlayerGameServices` extends it for a round game whose `game.players` is a Dictionary of player objects (`u<session id>` keys, each with `controller`, `health`, `entity_id`, `team`, `place_at`): it answers the stock admin verbs, the teleport hooks, the team seam and the round hook, so a game keeps only its chat rules, its voice and `_mod_extra_abilities()` (a respawn). Hooks: `_mod_movable(p)`, `_persist_on_respawn()`, `_player_key(id)`; set `bridge` before `setup`.

Two things are the base's rather than the game's, and both have a bug behind them in the obvious alternative:

- **The commands are unbound in `_exit_tree`.** They are registered on the server's console, which outlives this layer; a module unload that left them there hands the next `noclip` to a freed object.
- **`GSGameRoster` calls `forget_player(userid)` on every follower as somebody leaves**, beside `forget_voter`. Who a player was frozen or noclipped by is keyed on a userid, and the next person given that userid must not inherit it.

What a respawn means is the game's, so a subclass calls `mod_player_respawned(id)` from its own spawn path.

## The hooks the first converted game needed

The first hand-written game moved onto both bases (a 2D lobby, since scratched) found five places the base had no question to ask, each worked round in its subclass. They are hooks now, each with a default that is exactly the old behaviour:

| Hook | Default | What it replaced |
| --- | --- | --- |
| `GSGameServices.setup(null, …)` | allowed; only what is bound to a server is skipped (the tool commands, the relay's "tell the clients", the admin and audit seams, each already answered "no server") | a copy of the whole sequence minus the one guard that refused a null server: the duplication this addon exists to end |
| `_can_hear(listener, speaker, listener_at, speaker_at) -> bool` | `true`, wired into both routers' `can_hear_fn` | setting `can_hear_fn` on chat and voice after `super.setup` |
| `_mod_configure_tools(tools)` | nothing; called after the handlers and refusals, before the tools enter the tree or a command is bound | a `_build_mod_tools` override calling `super` and then setting `goto_standoff` and `persist_on_respawn` |
| `_peer_can_receive(peer_id) -> bool`, and `send_backlog(peer_id)` | `true`: `add_peer` sends the backlog at seating | an `add_peer` override that dropped the backlog, because a client that builds its scene after it is seated turns a line sent then into a "Node not found" |
| `GSGameModule._can_tick() -> bool` | `true` | a `_physics_process` override that skipped the tick while a game change had freed the world |

`_can_hear` is asked only of listeners already inside a proximity channel's range, so the default costs one call per such listener and nothing elsewhere.

## Hibernation

After `_game_load`, `_follow_hibernation()` searches the module's subtree for anything answering `follow_hibernation(server)` (gs-vote's `GSVoteDirector`, gs-map's `GSMapSession`, found by the method and named nowhere), hands it the server, then calls `_game_hibernation(hibernating)` on every `hibernation_changed`. Every game here builds its vote under its module, so a game on this base gets "the map clock waits while the server is empty and starts again from the top when somebody joins" without a line; a clock that is the game's own rule (a ballot timer, a round) is reset in `_game_hibernation(false)`. The teardown disconnects it.

## Stats sessions

`GSGameModule.stats_feed` (`GSGameStatsFeed`) listens to the roster's `seated` and `unseated` signals and calls `begin(key, name, {is_bot, map})` and `end(key)` on a GameSpice Stats tracker, set as `stats_feed.tracker` or registered as the service `gs_stats_tracker`. Duck-typed: no tracker, nothing happens. A bot is a `local` session (no transport peer), which is how GameSpice Bot's players are seated; a seat never carries a `tmc_user`. The key is `key_for(session)`, stable across reconnects and restarts and different on every server: GameSpice Platform's profile key, else the backbone's issued `scoped_key` claim, else a GameSpice User `GSUserScope` HMAC of `session.uid()` (members and `guest:<device>` guests alike) under a key generated once into `scope_key_file` (`user://stats_scope.key`; back it up, losing it renames every player). A bot or a session with no identity keeps `u<userid>`; never an account id, so GameSpice Stats' reporter refusal of `backbone:` ids never fires. Two seats on one uid at once (two guests on one device, a reconnect before the old seat times out) get `<key>-<userid>` for the second. GameSpice User is loaded by path. A game that drives its own tracker sets `open_sessions = false` and asks `key_for` (or holds its own `GSGameStatsFeed` and calls `forget(userid)` on leave); `player_key_fn` replaces the lot. **A key is cached at the first ask and never changes by itself**, so a game's stats do not split mid-session; if the profile key arrives later (a late admission, `player_admitted` after the seat), the guest-derived key stays until the game calls `upgrade(session)`, which moves the seat to the profile or issued key and, for an open session, ends it under the old key and begins it under the new. The old key's row is not merged.

## Reporting stats to the backbone: `stats_report`

One cvar, `stats_report` (default 1, archived; `stats_report 0` opts out), turns on ticket-authenticated stats reporting for any game. `GSGameModule.bind_stats_report(apply, legacy)` (or `GSGameStatsReport.bind(module, apply, legacy)` from a `GSModule` that is not a `GSGameModule`) registers it; a `GSGameModule` binds it by itself at load, and a game that drives its own tracker calls it again once that exists, which replaces the first binding. Switched on, it sets `report_to_backbone` on the tracker (the module's `stats_feed.active_tracker()`, else the registry service `gs_stats_tracker`), declares the schema and adds a flush timer; the reporter signs every post with the registered `gs_backbone_client`'s own ticket, so the owner configures nothing else. The achievement tracker beside the stats tracker (the progress node's `achievements`), else the registered one, follows the same switch, also when the game passes its own `apply`. Without a backbone client holding STATS_WRITE it stays off and logs one info line. A client that registers later (a server's first enrolment) applies the switch again. On GameSpice Server api 25 a planned quit waits up to 6 seconds for the stats, boards (GameSpice Stats' and a game's own `boards`), achievements and points not filed yet (`gs_game_stats_drain.gd`, a child of the module). Whether the site accepts and shows the stats is website-city's approval, not this cvar's. `apply` (func(on: bool) -> GSResult) replaces the default for a game that drives its own tracker, as FC and zombie zone do. `legacy` names old cvars (`arena_stats_report`, `zz_report_progress`) that stay registered as aliases: setting either moves the other and applies once, and a cfg that sets only the old name still turns reporting on. `stats_report` belongs in a game's `game.yml` `cvars:` next to its other switches.

## App points and the Store page

A `GSGameModule` attaches `GSPointsReporter` (`module.points`) when the server has an app id and an integration key (`user://app_points.json`, or the reporter's environment variables); a game reports with `report_points(session, event_key, count, meta)`, which fails quietly without one. `GSGameClient` adds the in-game Store page to the Escape menu when the store addons are present; `use_store_page = false` leaves it out.

Round-end and achievement events are the same in every game, so call the helpers in `gs_game_points.gd` (by path): `wire_rounds(self, world.match_node)` files `round_played` for each seated player unless the round was abandoned, and `report_userid(self, userid, "<id>_achievement")` files one for a connected player.

A game whose figure is the eighteen-skin kit on one mesh takes `gs_game_site_skins.gd` for its avatar documents: `identity_layer.stock_avatar_fn = Skins.stock_avatar.bind(SCHEMA_ID)`, `avatar_translate_fn = Skins.from_site.bind(SCHEMA_ID)`, `Skins.schema(SCHEMA_ID)` and `Skins.skin_index(avatar, SCHEMA_ID)`.

## Cloud saves

A signed-in player's save, kept on the site for this app and written only by the server. It needs GameSpice Save (api 4) and a server credential with the `SAVES_READ` and `SAVES_WRITE` scopes; without them nothing is read or written and the game plays on.

```gdscript
func _cloud_save_slot() -> String:
	return "main"

func _cloud_save_loaded(session: GSClientSession, payload: Dictionary) -> void:
	coins[session.userid] = int(payload.get("coins", 0))

func _on_coins_changed(session: GSClientSession) -> void:
	save_to_cloud(session, {"coins": coins[session.userid]})
```

| Rule | Why |
|---|---|
| The save arrives after the player is seated | The site is asked when they join; `_cloud_save_loaded` runs once, when it answers |
| `save_to_cloud` returns false until then | A slow read must not be overwritten by a new player's values |
| A guest is never saved | They have no key; `_cloud_save_loaded` is not called |
| Call it on every change | Writes are gathered and sent every `cloud_flush_seconds` (GameSpice Save's settings) |
| `quit` and an auto-update wait for unsent saves | GameSpice Server api 25; a killed process loses what was not sent yet |

A module that is not a `GSGameModule` calls `attach(self, server)` on `runtime/gs_game_cloud_save.gd`, connects `loaded`, and calls `join`, `save` and `leave`.

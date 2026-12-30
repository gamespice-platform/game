<p align="right"><a href="../README.md">← Back to README</a></p>

# Hosting GameSpice Workbench in a game

`GSGameWorkbench` (`runtime/gs_game_workbench.gd`) mounts GameSpice Workbench's in-game window and, when asked, its loopback HTTP page. GameSpice Workbench, GameSpice Menu and GameSpice UI are reached by path: a build without them logs one line and has no workbench.

| | Default |
| --- | --- |
| Panel (`;` by default, rebindable as `bind_workbench`; console `workbench`) | on in the editor, debug builds and for a listen host; off in a production build; never on a dedicated server |
| HTTP | off everywhere until `workbench: enabled: true` in `cfg/server.yml`; binds 127.0.0.1; the token is read from `token_file` (a random one is made at `user://workbench.token` when that file is missing) |
| Who may edit | the panel's own actor only where `local_allowed` (editor, debug, listen host); everyone else through `permit_fn(actor, flag)`, the game's admin or console permit |

## Wiring a game

```gdscript
var wb := GSGameWorkbench.new()
wb.listen_host_fn = func() -> bool: return is_listen_host
wb.permit_fn = func(actor, flag) -> bool: return admin_permit.call(actor, flag)
wb.cvars_fn = func() -> Dictionary: return changed_cvars()   # optional, written to game-cvars.yml
wb.add_set(binder.profile_set(), "Game settings")           # each GSProfileSet worth tuning
add_child(wb)
wb.start(profile_runtime)        # the game's GSProfileRuntime, so edits replicate
client.add_workbench(wb)         # menu overlay awareness and the `workbench` console command
```

Export builds need `*.html` in the preset's `include_filter` for the HTTP page. The round trip (Export changes as defaults, Import) is described in GameSpice Workbench's README.

## Accounts (API level 20)

`GSGameWorkbench.accounts` is on by default: when gs-auth is running a ticket key (`GSAuthServer.config.ticket_public_key` and `server_id`), a connect ticket is also accepted as the HTTP bearer, verified offline by `GSGameWorkbenchAuth` (audience-checked, expiry required, not burned). Only the uids in `admin_uids` and the groups in `admin_groups` of the `workbench:` block are let in; with neither listed nobody is. The game's own policy still decides each flag: `account_permit_fn(uid, flag)`, which falls back to `permit_fn`. `account_resolver` (`Callable(token) -> identity or null`) replaces the ticket check; `accounts = false` turns the whole thing off; `account_gate` is the gs-workbench `GSWorkbenchIdentity` once attached, else null. gs-auth and gs-workbench are reached by path, so a build without them has no account login and no error. Set the hooks before `start()`; a game wires nothing else.

## The server's thread cvars

`start()` adds a **Server threads** set to every game's panel when a `GSServer` is registered: `sv_worker_threads`, `sv_threads_net`, `sv_threads_npc` and `map_load_threads` (`THREAD_CVARS`), each field built from its cvar (range, description, current value). An edit sets the cvar, which GameSpice Server applies live; Save writes `cfg/server/addon/gs_server/threads/server.yml`, and the next `start()` applies that file to the cvars before anything reads them. Only what an edit moved is pushed, so a cvar changed at the console since is left alone. `thread_cvars = false` leaves the set out. `cvar_set(console, {name: type}, kind, addon)` and `bind_cvar_set(set, runtime, console)` build the same thing over any other cvars.

## The relevance cvars

`GSGameNetcode.build` registers `net_interest_radius`, `net_far_every` and `net_far_distance` on the server console (`GSGameRelevance`, archive flag) and follows them into the manager's default `GSNetInterestDistance`, live; a game that assigns its own interest strategy is left alone. 0 keeps the game's value; the radius is a ceiling (the smaller wins), the far pair replaces. The same names in the operator's `server.yml` seed the defaults. The workbench offers them as a "Relevance" set; Save writes `cfg/server/addon/gs_server/relevance/server.yml`, applied at the next start (the console changes them at once). `GSGameWorkbench.relevance_cvars = false` hides the set. The same bind registers `net_skip_idle` (`GSNetConfig.skip_idle_snapshots`) and `net_visibility` (`GSNetInterestDistance.visibility_enabled`), 0/1, seeded from the game's own value, live; `net_visibility` only cuts on a map whose PVS the game handed over with `GSGameModule.use_map_visibility(world)` (a converted BSP map with a `vis` record, placed at the origin).

## NPC level of detail

`GSGameModule.attach_npc_lod(spawner)` (a game calls it once, from its `_follow_npc_threads`) hands the horde spawner to `GSGameNpcLod`, which each tick copies `sv_threads_npc` into `path_workers`, applies `npc_sense_quiet` to the spawner limits and, when `npc_lod` is 1, advances GameSpice NPC AI's scheduler. All cvars default off and appear in the workbench as "NPC level of detail". Requires GameSpice NPC and GameSpice NPC AI in the game.

## Remote admin of a running server (API level 30)

Flagged admins edit profiles from a connected client; nobody else even gets a panel. On by default since API level 76 (`sv_workbench_remote 0` turns it off); the admin flags still decide who gets a panel.

- **Wire.** `GSGameWorkbenchMessage` (both directions, reliable, not required) carries ask, request, reply and access frames. `GSGameNetcode.build` serves it; a client's bridge calls `GSGameWorkbenchMessage.register(net)` (or `GSGameWorkbenchRemoteClient.attach(net)`) before the schema seals.
- **Server.** `GSGameWorkbenchRemote` (found with `GSGameWorkbenchRemote.of(net)`; `wb.serve_remote(net)` binds it to the api, the console cvar and `GSServer.admins`). Every request is checked in order: cvar on, an identified account (a guest is never an admin), size (4096 bytes), rate (4/s, burst 8 per peer), then the flag the op needs, held now through `GSAdminManager.uid_has_permission`, so a revoked admin is refused on the next edit. Only then does the api see it, as the actor `remote:<uid>`, and the api's permit asks again. A refusal is a WARN with the uid and peer; an applied edit is an INFO `workbench edit` line with uid, peer, op, kind, id, key, old and new. Edits reach clients only if the game attached a `GSNetProfileLink` to the manager (before the seal, on both ends; `peer_joined` per ready peer, `release` on exit): that link is what sets the runtime's `broadcast`, nothing in `serve_remote` does.
- **Client.** `GSGameWorkbenchRemoteClient` asks once connected and is told `allowed` and the flags; `poll()` on the server tells it again when the flags change, so a revoked admin's panel is freed. Set `wb.remote_client` before `start()`: no panel node is built until the server allows it (`panel_built` tells the host to mount it, `host_on` does), edits go to the local copy and are forwarded (`GSWorkbenchApi.forward`), and the server's reply or replicated row is the truth. The key and `workbench` do nothing visible for anybody else (the console says `workbench: not allowed`).
- **No local trust against a remote server.** `local_allowed(editor, debug, listen, remote)`: set `wb.remote_fn` to "connected to somebody else's server"; only a listen host stays trusted then.
- **Wired in** game-fatal-contact, game-zombie-zone, game-airdrift, game-hide-n-seek, game-murder-mystery, mg-prop-hunt, mg-buses-from-hell, mg-dangerous-delivery, mg-wipeout, mg-deathrun, mg-smash-copter and mg-look-at-me and game-hungario, wired before level 76 with `sv_workbench_remote` at 0 (now default 1). Still open: game-playlot.

### Hosted solo: the player's own server process (API level 84)

A game that plays solo against a server process it starts itself has no admin account there. The parent proves itself with a secret made per launch:

1. Parent: start the process with `GSGameHostProof.start_process(path, args)` instead of `OS.create_process` and keep `proof` in memory; it travels in the child's environment, never in the arguments or a file. Set `remote_client.proof` before `ask()`.
2. Child: build a `GSGameWorkbench` (`dedicated = true`) like the dedicated server does, then `var remote := wb.serve_remote(net); remote.owner_proof = GSGameHostProof.take()`. Without step 2 nothing changes, so a dedicated server keeps its admin rules. Take the secret even when it is not used.

The session that sent the secret holds every flag until it ends. It needs no account and no `sv_workbench_remote`, and is not rate limited. Any other peer is judged as on a dedicated server.

### Moving edits to a server

`workbench export` (or the panel's button) writes a folder and a zip with every value that differs from the shipped defaults, including those saved in earlier sessions when the files are the player's own. `workbench import <folder or zip>` applies it and saves it: on the target server's console (needs `root`), or from the client of an admin there. Covered is whatever is a profile set: tuning, player spawns, weapon spawns, and zones and flag stands as far as the game lets them be edited and reads them. Cvars are listed in the export but not imported. `edits.json` of Shift+F9 is a different format and is not read here.

## The Players and Match pages (API level 89)

The panel's Players and Match pages are fed by the host: a local panel from this process, a remote admin's from the server (op `feed`, paged under the wire cap). A remote refusal is shown on the panel.

| Sent to a remote admin | Needs |
| --- | --- |
| all players | `kick` or `ban` |
| bots only | `cvar` |
| maps and the current map | `changemap` |

| Source | Default | Override |
| --- | --- | --- |
| Players | a `GSServer`'s playing sessions | `players_fn` () -> Array of `{id, name, sub, tags, ping, bot}` |
| Solo players, and bots beside sessions | the match's `workbench_players()`, `players` or `drivers` dictionary, or `players()` | `solo_players_fn` |
| Maps | the `map` command's completer and `GSGameManager.current_map()`; with no `map` command or an empty list, the match's maps | `maps_fn` () -> `{maps, current}` |

The match is found from the workbench's parents (and, on a dedicated server, the parents of the net manager given to `serve_remote`): a node, or its `game` or `world` property, with a roster or maps (API level 91). A game with none of the shapes below declares these on that object:

| Need | Read from the match | Else declare |
| --- | --- | --- |
| Players | `players` / `drivers` dictionary, `players()`; bots by `is_bot` or `bot_ids()` | `workbench_players()` -> Array of `{id, name, bot, tags}` |
| Maps | `change_map_now`, `change_course_now`, `change_house` or `set_mountain` with their map lists | `workbench_maps()` -> `{maps, current}` |
| Change map | the same method | `workbench_change_map(id)` -> `GSResult` |

A change of map runs `map <id>` where that command exists, else the match's change method.

### Wiring a game

1. Server: make the workbench and the bridge's `ensure_runtime()` runtime before the netcode, call `GSGameWorkbenchRemote.serve(net)` and attach a `GSNetProfileLink` to that runtime (`peer_joined` for each ready peer, `release` on unload), all before the seal; after the seal call `wb.serve_remote(net)`. If the link drops sends to a peer that is not ready yet, call `GSGameWorkbenchRemote.of(net).peer_ready(peer)` when it is, or the answer to its first `ask()` is lost.
2. Client: before the seal create `GSGameWorkbenchRemoteClient.attach(net)` and its own `GSNetProfileLink` over the client's runtime; set `wb.remote_client` and `wb.remote_fn` before `wb.start(runtime)`, and call `ask()` once playing.
3. Keep the local workbench for offline play only; online, only the remote one is trusted.
4. `examples/headless_net.gd` gets a section that registers both ends in that order and checks that an admin's edit applies and replicates, and that a guest, a non-admin, a revoked admin and the cvar off are refused.

Test: `examples/headless_workbench_remote.tscn` (the real-api half needs `addons/gs_workbench` linked and is counted as skipped otherwise).

## Server settings, actions and HTTP (API level 76)

- **Keys**: F9 (map editor) and `;` (workbench) are read in `_input`, so a menu or HUD layer cannot swallow them, and work in release builds. A refusal is no longer silent: `GSGameWorkbench.denied(reason)` and `GSGameMapEditMode.refused(reason)` fire, a warning is logged, and `GSGameClient` puts the reason on screen (`notice_fn`, else the menu's toast, else the chat) for every workbench and map editor in the tree, with no game wiring. The pause menu's Server page always lists both buttons once their nodes exist, disabled with the reason (`denied_reason()`, `GSGameMapEditMode.refuse_reason()`) when the player may not use them. The old cause of "F9 does nothing" online was `sv_workbench_remote` defaulting to 0, so no client got a panel.
- **Server settings**: `GSGameServerSettings.install` turns every console cvar into a page (grouped by name prefix, `server_<prefix>`). Plain cvars are editable by moderators; protected, cheat, permission-flagged and secret-looking ones (and the workbench's own) go to the `server_admin` kind, which needs the `root` flag. Edits apply live and persist through the workbench profile.
- **Actions** (`GSGameAdminActions`): bot_add, bot_remove, bot_clear (flag of `bot_quota`), kick, ban, changemap, restart_round (set `workbench.restart_round_fn`), http_on, http_off (config flag). Each is re-checked against the actor's flags on the server. Remote clients get them as a "Server actions" card (`GSWorkbenchOverlay.add_actions`).
- **HTTP**: on by default (`sv_workbench_http 1`); `sv_workbench_http_allowed 0` forbids it and the on action refuses. `workbench http [on|off]` and `workbench action <id> [args]` are console commands.

## In-game map editing: GSGameMapEditMode

`runtime/gs_game_map_edit_mode.gd` hosts the gs-workbench spawn editor inside a running match. A key (`gs_map_edit_toggle`, F9 by default, distinct from the workbench `;`) turns it on and off; while on, a click places a spawn at the crosshair through the workbench api, so the actor's permission (`edit_flag` and `save_flag`) is checked and the profile is saved. The actor is the remote client's when `workbench.remote_client` is set, the local one otherwise. The game wires `world`, `camera_fn`, `ray_fn`, `map_id_fn`, `shown_fn`, `typing_fn` and `team_count`, listens to `edited`, and gates its fire input while `is_active()`.

Test: `examples/headless_map_edit_mode.tscn` (needs `addons/gs_workbench` linked, skips otherwise).

The window it opens, and how another addon adds a tab: [map-edit](map-edit.md#the-editor-window-and-its-providers).

### Games with no spawn editor of their own: GSGameMapEditSpawns

`runtime/gs_game_map_edit_spawns.gd` (api 79) is the spawn-override data model for games that have none. The game gives `make(game, map_id_fn, base_fn)` the map's own points (`base_fn(map_id)` returns `[{id, pos, yaw, team}]`), calls `register(wb)` before `wb.start`, then `attach_when_ready(host, wb, camera_fn, world_fn)` (or `attach` once `wb.api` exists). F9 then edits the saved `spawn` profile of the running map, and the game spawns from `spawn_list(team)` so removed points are gone and authored ones are in. `applied_fn(map_id)` fires after a save, for a game that wants to respawn at once. A box-world style doc (`spawns: {side: [{at, yaw}]}`, GSMapBoxWorld's) is `doc_points(doc, ["hiders", "seekers"])` for `base_fn` (side i is team "i+1"), and `seat(team, n)` answers `[pos, yaw]` with the same ring rule as `GSMapBoxWorld.spawn` (`[]` when the team has no point; fall back to the map's own). A game's `headless_workbench` overrides `_make_spawn_model()` (api 81) to run the F9 checks. Suite: `examples/headless_map_edit_mode.tscn`.

### The world-doc editor (Shift+F9)

The same node also edits a converted map's world json (`worlds/<id>/<id>.json`, GameSpice Spawn's `docs/world-edit.md`): spawns, control points, regen volumes and entities. `gs_map_world_edit_toggle` (Shift+F9) or `toggle_world()` opens it, and `start_world(path, id)` opens a given file. The path comes from `world_doc_fn` (a Callable that returns the json path) and the map id from `map_id_fn`. `world_permit_fn` gates it, and falls back to `may_edit()`. A refusal is `GSError.CODE_FORBIDDEN`.

| File | What it holds |
| --- | --- |
| `runtime/gs_game_map_edit_world.gd` | The editor: it opens the doc after applying an existing `edits.json`, and drives GameSpice Spawn's check view as gizmos. It holds the edit verbs, mode tags, the check overlay (V, with `,` and `.` to change mode), undo and redo (no cap by default), the export and the key map. |
| `runtime/gs_game_map_edit_world_panel.gd` | The right-edge panel. Body text is 19 px at 1080p; it redraws on `changed` and scrolls with no line cap. Items are named by `name_of(list, key)` (GameSpice Spawn's `GSSpawnCheckView.label_of`: "spawn 3 (red)", "new spawn 1 (any team)", "point A", "regen 1"), never by raw doc keys, and the history line reads "undo steps, redo steps, records edited". |
| `runtime/gs_game_map_edit_world_pick.gd` | Ray picking of points and volume boxes. |
| `runtime/gs_game_map_edit_world_export.gd` | Where `edits.json` goes and what is written to it. It is written beside the world, or under `user://world_edits/<id>/` in an exported build. The file's earlier ops are kept before this session's; Ctrl+Shift+S replaces them instead. A patch that does not apply cleanly to the world as read is refused. |

GameSpice Spawn's `edit/` scripts are loaded by path, so a build without them gets no editor (`world_available()`). The game's own parts are:

- `world_doc_fn`;
- optionally, `world_mode_tags`, `world_entity_classes` and `world_nav_fn`;
- a console command or menu entry that calls `toggle_world()`.

A maps repo bakes the exported file in with gs-map-convert's `apply_world_edits.py`.

Test: `examples/headless_map_world_edit.tscn` (needs `addons/gs_spawn` linked, skips otherwise).

## The suite base: GSGameWorkbenchSuite

`GSGameWorkbenchSuite` (`qa/`, extends `GSGameCheckSuite`) is the whole body of a game's `examples/headless_workbench.gd`: override `_make_config()` and `_make_binder(config)`. It opens the window, edits one field per profile set (so one per bound group when the binder is grouped) through `api.handle`, and checks the live config changed, the export holds the key in the cfg layout, the written file loads back through a strict binder, and a second actor needs a permit. Checks: 7 plus 3 per set.

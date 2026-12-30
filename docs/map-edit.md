<p align="right"><a href="../README.md">← Back to README</a></p>

# Map edit commands

The runtime edit layer (props, spawns, zones, points over the base map, synced to clients) is [map-layer.md](map-layer.md).

`GSGameMapEdit` is the admin command set from GameSpice Spawn's `docs/map-data-tools.md`: `spawn_list`, `spawn_add`, `spawn_set`, `spawn_remove`, `spawn_toggle`, `spawn_test`, `spawn_strategy`, `nav_rebake`, `nav_link_mark`, `nav_link_add`, `nav_link_remove`, `mapdata_save`, `mapdata_revert`, `mapdata_export`, `mapdata_import`. Every command needs `map_edit_flag` (default `config`).

It is duck-typed on the host (`add_command` or `command`) like `GSModToolCommands`, and on three collaborators the game assigns: `points` (GameSpice Spawn's `GSSpawnPointSet`), `store` (GameSpice Map's `GSMapDataStore`: `load`, `save`) and `nav` (`rebake`, `add_link`, `remove_link`, `links_dict`, `load_links`). A missing collaborator makes its commands reply with a plain refusal. The contract is on the class doc.

`GSGameMapEditBundle` builds and checks the bundle. When the project has GameSpice Map's `GSMapDataBundle` (found by path, so GameSpice Game names no GameSpice Map class and does not require it) it makes and imports through that class, which is what GameSpice Map's stores take; without GameSpice Map it falls back to a dictionary of the same shape with the same checks. Import refuses another map id, needs `force` for a different version or digest, keeps only known sections and caps strings, counts and depth.

Edits change the working set; `mapdata_save` persists it. Every edit is an INFO line and an audit record with the admin's id. Test: `examples/headless_mapedit.tscn` (fake host, set, store and nav).

## The overlay

`GSGameMapEditOverlay` is the client half: a `Node3D` the game places in the world, fed dictionaries (`points.to_dict()`, `nav.links_dict()`) through `set_points` and `set_links`, so it names no gs-spawn or gs-bot class. Each point is a pole coloured by kind (blue player, red npc, purple both) and tinted by team (`team_colors`, else a hue from the name), a disc and ring for a radius, an arrow for the facing, grey when disabled; hand-made links are lines and `nav_mesh` is drawn when `show_mesh` is on. The markers draw through walls so an admin sees what is behind them.

`pick_ray(origin, dir)` returns the marker nearest the ray and `pick_from_camera()` does it from the current camera and opens the panel; the game binds the key and keeps the mouse free while the panel is open. The panel is a `GSGameMapEditForm` built from the schema the game assigns to `schema` (`GSSpawnPointDef.schema()`): one row per entry, so a new setting is a new row with no UI change. Apply sends `spawn_set <id> key=value...` for what changed only, and the buttons send `spawn_toggle`, `spawn_test` and `spawn_remove`, all through `send_fn` (a console or chat line, `command_prefix` first). The overlay validates nothing: the server does, as for typed commands. Test: `examples/headless_mapedit_overlay.tscn`, which also feeds a form's line to the real `GSGameMapEdit`.

## The world-doc editor

A converted map's world json (spawns, control points, regen volumes, entities, mode tags, and whether each prop is static, physics or explosive) is edited in game by `GSGameMapEditMode`'s world editor (Shift+F9), which exports an `edits.json` for the maps repo: [workbench](workbench.md#the-world-doc-editor-shiftf9).

## The editor window and its providers

F9 and Shift+F9 open one window (api 86). Its tabs are kinds of thing on the map: spawns, weapon spawns and map zones (the workbench's profiles), the converted map's world doc, and whatever another addon registers. Every tab has the same list with search and filters, palette, click and box selection, handles with grid snap, properties, undo and redo, unsaved mark, save, revert, export and import. F9 opens on the spawns, Shift+F9 on the world doc.

| File (`addons/gs_game/runtime/`) | What |
| --- | --- |
| `gs_game_map_edit_provider.gd` | the interface: one tab's objects. Every member has a default |
| `gs_game_map_edit_duck.gd` | a provider that does not extend it (api 92) |
| `gs_game_map_edit_points.gd`, `gs_game_map_edit_world_provider.gd` | the two built-in providers, over the workbench's spawn editor and the world doc editor |
| `gs_game_map_edit_model.gd` | tabs, filters, selection, snap, and one undo step per action |
| `gs_game_map_edit_shell.gd` | the window: mouse, keys, layout. It asks for a free pointer through the `gs_pointer_modal` group |
| `gs_game_map_edit_{bars,list,inspector,gizmo,drag,files,look}.gd` | its parts. `look` is the only place a colour comes from: `GSUiTheme` tokens, or the engine's default theme without GameSpice UI |

It opens in aim mode: the player walks and looks, a left click places or selects at the crosshair, the wheel picks what is placed, and a box takes two clicks (one corner, walk, the other). Hold Tab and right-click for the cursor, which stays after Tab is let go; picking an item or right-clicking the view returns to aiming. V flies (WASD, Space, C, Shift). Escape steps back (corner, drag, item, selection, cursor) and then closes the editor; it never opens the game's menu.

Another addon adds its objects without GameSpice Game knowing it:

```gdscript
extends "res://addons/gs_game/runtime/gs_game_map_edit_provider.gd"

func id() -> String: return "timer_zones"
func title() -> String: return "Timer zones"
func refuse_reason() -> String: return "" if _may_edit() else "you may not edit zones"
func kinds() -> Array[Dictionary]: return [{"id": "start", "label": "Start"}]
```

- The mode registers one itself, **Props** (`gs_game_map_edit_props.gd`): the edit layer's props with a searchable palette with pictures, place, turn, pitch and roll, size or scale, swap, solid on or off, [static or physics, explosive](map-layer.md#physics-props), duplicate, delete, undo. It shows when the map has a layer and the player may edit; a game without it calls `unregister_provider("props")`. Save and import act on the whole layer file, not only the props.
- A game with vehicles registers **Vehicles** (`gs_game_map_edit_vehicle_pads.gd`, api 101): `Pads.new(world_doc_fn, vehicles_fn, may_fn)`, `teams_fn` (ids or `{id, label}`) makes the team a choice; without it it is text. Spawn pads with vehicle (or **Random vehicle** and what it picks from), team, a player range (`min_players`/`max_players`, 0 no limit), respawn and return times and enabled ([the schema](../../gs-vehicle/docs/pads.md)); removing every pad and saving stays removed. Saved beside the world document as `<id>.pads.json` (`user://world_edits/` in an exported build), which GameSpice Vehicle's `gs_vehicle_pads.gd` reads. `applied(pads)` is the live apply. No world document or no vehicle, no tab.
- `mode.register_provider(provider)` before or while the editor is open, `unregister_provider(provider)` to take it back. A provider that refuses has no tab, and one that allows opens the editor even in a game with no spawn editor.
- Objects are string ids. `rows()` lists them, `placement(id)` says where one is and whether it turns and resizes, `outline(id)` is its box around that place, `place(id, to)` writes a finished drag. Dragging previews; the provider is written once, on release.
- One write is one entry in `undo_count()`. The model groups the writes of one action, so a provider does not think about multi-selection.
- Emit `changed` after any write, `status(text)` for a line in the footer, `selection_wanted(ids)` to select from outside.
- `save`, `revert` and `import_text` return an empty string or the reason they failed. Exports go to `user://map_exports`.
- Closing with unsaved changes asks for the key again within six seconds.

Test: `examples/headless_map_edit_shell.tscn`, which also fails on a colour written into any `gs_game_map_edit*` file.

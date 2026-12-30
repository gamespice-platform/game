<p align="right"><a href="../README.md">← Back to README</a></p>

# Map layers

One file per map that loads over the base map at runtime: player and weapon spawns, zones, control points, regen volumes, entities, props placed from installed assets, and edits to the map's own items. Nothing is republished: the server keeps `user://map_layers/<map>.json`, and clients get it on joining and on every change.

Order of precedence: the base map, then the layer, then the F9 profile overrides.

| Class | What it is |
|---|---|
| `GSGameMapLayers` (runtime) | The node on each end: open, save, import, export, sync. `GSGameModule.report_map` opens the server's. |
| `GSGameMapLayer` (core) | The document and the editing calls. |
| `GSGamePropCatalogue` (core) | The props an editor can place: every model under `res://addons/gs_map/props`, plus folders a game adds. |
| `GSGameMapLayerProps` (runtime) | Draws the props in batches per 64 m cell and gives them collision. |

## Editing

An editor uses the same calls on a server, on a client and solo:

```gdscript
var layers := GSGameMapLayers.of(net)
var id: String = layers.layer.add_prop("crate", at, Vector3(0, 90, 0)).value
layers.layer.move("props", id, to)          # rotate(degrees), scale, change, copy_item, remove
layers.layer.begin_group()                  # several edits, one undo step
layers.layer.end_group()
layers.layer.undo()
layers.save()
```

- A client's edit shows at once and goes to the server, which checks the remote workbench's edit flag. A refusal emits `refused(why)` and puts the client's copy back.
- Saving needs the save flag. An edit by somebody who holds it is written about 2 seconds later (`save_delay`); an edit by somebody who does not is live until a holder saves.
- While dragging, move a ghost (`catalogue.instance(id)`) and commit once on release: every commit redraws the prop's cell.
- `props.prop_at(collider, shape)` names the prop a ray hit.

## Wiring a game

1. Attach: nothing to do in a game that calls `GSGameWorkbenchRemoteClient.attach` on the client and `GSGameWorkbenchRemote.serve` (or uses `GSGameNetcode`) on the server, both before `messages.seal()`; all of them attach the layer. Another game calls `GSGameMapLayers.attach(net)` itself. An old client without it still connects and sees no layer.
2. Open: `GSGameModule.report_map(map_id)` does it. A game with its own module calls `open(map_id)` on `GSGameMapLayers.of(net)` on each map load.
3. Converted maps: `GSGameMapLayers.patch_world(world, map_id)` on the world dictionary before the game builds control points, volumes and entities from it.
4. Player spawns: `GSGameMapEditSpawns.sites` already includes the layer's. A game with its own list, weapon spawns and zones read `layer.table("spawns" | "weapons" | "zones")`, which are the shapes GameSpice Spawn's `GSSpawnOverrides`, `GSWeaponSpawnOverrides` and `GSZoneOverrides` take.
5. A game that runs in its own world sets `world_fn` to the node the props go under.

Points, volumes and entities are read when the map is built, so an edit to them shows on the next map load. Props and spawns are live. Bots do not re-plan around placed props: the navmesh is not rebaked.

## Physics props

Any prop can be static or physics, with kind, material, mass, health and an optional explosion (`core/gs_game_map_phys.gd`). A placed prop keeps it in its own `phys`; a change to a converted map's own prop is a `map_props` item, `prop-<index>`, whose `phys` is an object or `false` (static). Both sync, save, load and undo like any other edit, and the world editor exports the second as `props` operations, which the converter keeps over a regen.

A game spawns them with [GameSpice Props](../../gs-props/docs/phys-props.md)' `GSPropPhysField` and three calls:

1. `var rows := GSGameMapLayers.phys_rows(doc_rows, map_id, solids, authoritative)`: the document's `phys_props` with the edits on them. `solids` is the document's static boxes `[x,y,z,sx,sy,sz,yaw]`, which `drop` counts; use the returned rows everywhere the game reads `phys_props`, its static collision included. An untouched map gets `doc_rows` itself. A server process without a layer node reads the saved file.
2. `GSGameMapLayers.carry_phys(field, rows, map_id, authoritative)` after `field.build(...)`: placed props move with their bodies. They come back as static props when the field leaves the tree.
3. Join the group `gs_map_phys` and implement `map_phys_changed(map_id, authoritative)`, called at most once a frame: compute the rows again and, if they differ, build the field and the static collision again; the server then sends `field.snapshot()`.

Do not write the merged rows into the document a server sends: each end merges for itself, and undo needs the original. A game without the calls keeps every placed prop static. A placed prop's body is its box. Bots' navigation takes a change on the next map load. Test: `examples/headless_map_phys.tscn`.

## Collision and cost

Opening a layer of more than 64 props (`props.at_once`) builds it a cell at a time, 8 ms of each frame (`props.frame_ms`, 0 = all at once). A cell is solid once it is built; `props.building()` says whether any is left and `props.flush()` finishes now.

A prop collides with a convex hull per mesh, so the space under a table or between a ladder's rungs is solid. The physics tick pays for a hull's corners, so each hull is thinned until it is within `props.hull_tolerance` (0.03 m) of the mesh's hull along the 26 axis, edge and corner directions (between those directions it sat up to 0.124 m inside over 72 props); its box is unchanged, and 0 keeps every corner. `props.exact = true`, then `rebuild()`, uses every triangle instead. `"collide": false` on an item turns its collision off.

`examples/bench_map_layer.tscn`, once on ph-tmc-dev (2026-12-21): 1000 props 6 m apart, 204 KB on disk, 64 bodies moving among them, stock Godot physics.

| Measure | Result |
|---|---|
| Open the layer, the frame it opens in | 75 to 136 ms, three runs (was 343 ms with every prop) |
| Building it after that | 21 or 22 frames, 17.6 to 19.7 ms worst |
| 64 bodies' moves a tick, no layer | 0.31 ms mean, 0.48 worst |
| With hulls | 1.4 ms mean, 3.9 worst (3.5 and 19.7 with `hull_tolerance = 0`) |
| With `exact` | 9.1 ms mean, 68.6 worst |

## The wire

`GSGameMapLayerMessage`: the server announces a revision and a SHA-256; a client whose cache (`user://map_layers/cache`, 32 files, `cache_keep`) holds that hash downloads nothing, others ask for the document. Edits travel as small deltas numbered by revision, and a client that misses one asks for the document again. Bodies go in pieces at 60 frames a second a peer.

`layer.max_items` and `layer.max_bytes` bound a layer; 0 is unlimited.

Tests: `examples/headless_map_layer.tscn`, `examples/headless_map_layer_sync.tscn`.

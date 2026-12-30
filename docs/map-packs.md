<p align="right"><a href="../README.md">← Back to README</a></p>

# Map packs

Every game gets its external maps through this addon. The maps are never part of the game's import or native build (gs-bootstrap leaves map-pack links out).

## What a game does

1. Declare its packs in `project.godot`, the same ids as its `client/solo.json` in gs-server-deploy:

```ini
[gamespice]

maps/packs=PackedStringArray("gamemann/zombie-zone-maps")
```

2. Read the folders through `GSGameMapPacks.follow`, which also calls again when more are downloaded:

```gdscript
GSGameMapPacks.follow(catalogue.add_directory, "maps", _maps_arrived)  # reload the rotation, lay out if nothing is
```

3. Link gs-cloud. `GSGameClient` does the rest.

## A hosted solo is two processes

The server process (`GSGameSimServer`) has its own content client, so it has only the maps it mounts itself. `GSGameSimHost` lists and downloads before it starts the server, the server's follower host mounts what that recorded, and the client's M menu fetches a map and waits for the server to have it before asking. A process that builds a world and does not do this offers only the maps in the build. The suite checks all three.

## What the player gets

| Where | What |
| --- | --- |
| A native build or a run from the project | asked once to download every map; the menu's Maps page lists them with a button each |
| Under the web shell | the shell's own solo session; this addon makes nothing |
| Joining a server | a content client is installed, so the server's map downloads |

Downloaded maps stay on disk and are remounted at the next start. On a desktop the folder is gs-cloud's (docs/client.md, "Where downloads are kept"): app data for a local run, the GameSpice app's folder when it launched the game, or the one picked in Settings.

The M menu of a `GSGameClient` game does this itself in solo play: maps not on disk are listed as `Download` and picking one fetches it, then changes. The bottom-right bar stays up in play from the pick until the server has the map; "Download all" keeps it up the same way until every pack is in, and so does any `fetch_map()`; other background downloads stay hidden there. The "Download all maps?" question waits until no picked map is on its way (and 5 s more, for the change that follows); a pick made while it is open takes it down unanswered and it is asked again later. A game with its own picker that lets a player pick a map that is not downloaded lists `gs_solo`'s `available_maps()` and calls `fetch_map(id)` (game-playlot's `PlaylotWorldMaps`); doing so also means the question is never asked.

`--standalone_content=0` turns it off; `--solo-map <id>` fetches that map at start. Suite: `examples/headless_map_packs.tscn`.

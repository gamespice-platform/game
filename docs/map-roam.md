<p align="right"><a href="../README.md">← Back to README</a></p>

# Map roam

A walk through a whole map the way a player could, captured for the fresh judge ([visual-qa](visual-qa.md)) plus a programmatic material sweep that needs no judge. One implementation for every game: `GSGameMapRoam` (`qa/gs_game_map_roam.gd`, a `SceneTree`) and `tools/gs_game_map_roam.sh`. Tool-only: no API level. Its sibling for the shipped client playing a map is [real-match](real-match.md).

## What a game supplies

| File | What |
| --- | --- |
| `tools/map_roam.gd` | `extends GSGameMapRoam`; overrides `_load_map(id, holder)` (builds scene, lighting and collision under `holder`; returns `{scene, body, spawns, nav_source}`, plus `ladders`: the ladder volumes as `Array[AABB]`) `_load_original(id, holder)` (the same map unconverted, from its `<id>_orig` pack; same return; empty skips the original) and, as needed, `_scratch`, `_mount_pack` (`--local-packs`), `_default_maps` |
| `tools/map_roam.sh` | `exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_map_roam.sh" "$@"` |
| `tools/map_roam_shot.sh` | `exec bash addons/gs_game/tools/gs_game_visual_qa_shot.sh --script tools/map_roam.gd --out screenshots/map_roam --fps 5 --keep '^ROAM\|map_roam:' -- "$@"` (after `cd` to the repo; gpu.sh runs only a game's `tools/*.sh`) |
| `tools/map_roam.conf` | `MAP_ROAM_NAME`, `MAP_ROAM_REPOS` (judge `--repos`), `MAP_ROAM_ASSET_PACK` (the verdict's asset is `pack/map`), `MAP_ROAM_ASSET_PACKS` (`glob=pack ...` for maps that ship in another pack, e.g. `surf_*=fc-surf-dm-maps`) |

`--local-packs DIR` mounts every `<id>/` in DIR through `_mount_pack` and roams all of them (all maps of a regenerated pack set, before publish). Without `--maps` the game's `_default_maps()` run, at most `--map-count`.

## Run it

| Command | What |
| --- | --- |
| `tools/map_roam.sh --maps crackhouse,dm-overwatch` | capture on a GPU box (gs-game's driver, staging01/02 through `gpu.sh`), print coverage and flags, then the fresh judge per map |
| `tools/map_roam.sh --no-judge` | capture and sweep only |
| `tools/map_roam.sh --no-capture` | re-read `screenshots/map_roam/*/report.json` and judge the clips already there |
| `--publish [KEY]` | after the run, put every roam on the Nightly review item KEY (default `map-roams`), original as `before`, converted as `after` (gs-map-convert `tools/roam_publish.py`) |
| `--require-gpu` | never render on this machine: with no GPU box free the run ends with exit 76 and publishes nothing (batch drivers use it) |
| `--step 4 --spin 8 --max-frames 150 --eye 1.7` | metres between the places a camera may stand, frames per 360 spin, frame cap (up to 3 times that on a map of over 2500 samples, in proportion), eye height |
| `--min-coverage 80` | a map whose roam saw less of its floor than this fails the run (`MAP_ROAM_MIN_COVERAGE` in the conf sets a game's own; 0 = no floor) |

Run as gamedev from the checkout or a `~/wt` worktree, through `hv <worktree> local bash tools/map_roam.sh` when a queue slot is wanted. Never from a Chrome; the capture is Godot under xvfb on the box. Exit 0 needs a clean sweep, coverage over the floor and a production-ready judge.

## Original and converted

Each capture writes `screenshots/map_roam/_runs/<run>/<map>/` and then links `screenshots/map_roam/<map>` to it: the paths below read the newest run of a map, earlier and parallel runs keep their videos (`MAP_ROAM_KEEP_DAYS`, default 7, removes unlinked older runs; 0 = keep all). Packs are staged per run in `local_packs/<run>`.

After each converted map the roam writes `<out>/<map>/plan.json` (every camera position and yaw, the walkable samples) and, when the game's `_load_original` builds the map's `<id>_orig` pack, replays that plan on it into `<out>/<map>_orig/`: the same coordinates frame for frame, so a judge (or the owner on Nightly) compares the two at the same place. The original's report has `replays: <map>`; its coverage is the converted map's samples seen from the same shots.

## What it does

| Step | How |
| --- | --- |
| Walkable set | `GSBotNav` baked from the map's brushes (the game's `nav_source`, the same slab filter as its bots); triangle centres and edge midpoints thinned to 1.5 m. Only what a path from a spawn reaches, over the nav mesh plus its drop, hop (1.2 m jump) and ladder edges, so no roof or brush top a player cannot get to. A raycast grid (2 m, 1.9 m headroom) when nothing bakes |
| Stops | the spawns and chokepoints (a narrow-across, open-along spot, at most 12) get a spin: one for those within 10 m and in sight of each other, at most a third of the frames in all, farthest apart first. Every other frame goes to the view (a stand every `--step` metres, 8 directions) that shows the most floor no shot has shown yet, until 97% is seen, nothing adds a frame's worth or the frames run out (`qa/gs_game_map_roam_cover.gd`). Views into the void are dropped; the shots are walked nearest first |
| Frames | `<out>/<map>/_frames/roam/f_NNN.jpg`; gs-game's shot tool turns them into `roam_fp_sheet.png` and `roam.mp4` |
| Coverage | the share of walkable samples seen from some stop: in range (40 m), in the camera's frustum, with a clear ray. `coverage.png` is the top-down map, green seen, red missed, yellow spawns |
| Unseen | `unseen` in the report says why the rest was missed, with up to five places each (table below) |
| Sweep | at each stop, every mesh in view is checked once (surface by surface) |

## Hollow roam

Coverage is a share of the floor a way from a spawn leads to. If the nav is cut there (a door baked shut, no ladder, no teleport), the share is of a corner of the map and reads high: ctf-bank-job once had 100 % of its four spawn rooms. The report therefore also says:

| Field | Meaning |
|---|---|
| `reached_pct`, `floor_samples` | the part of all floor on the nav mesh a spawn leads to; under `--min-reached` (25; `MAP_ROAM_MIN_REACHED`) with one `cut_off` island bigger than all that was reached, the run fails, and so does `map_queue.py done` |
| `spawn_groups` | sets of spawns no way joins; more than one on a map whose teams meet is a cut |
| `cut_off` | the largest islands left out, with a point on each: roofs and hill tops belong there (a town reaches 23 % and is fine), rooms and streets do not |
| `under_ground`, `under_ground_at` | floor samples left out of the walkable set because they lie below the map's terrain (the collision shape named `Terrain`) with no ceiling between and nothing drawn there, such as a clip slab under a hill, with up to 24 of them; it lowers the number of samples coverage is a share of, so look at the points when the count is large |

`surf_*` maps only print the line: nobody walks a ramp, so their roam covers the start and the platforms it leads to.

The game's `_load_map` gives the nav what players use: `doors` (shapes shut for the camera, off for the bake), `ladders`, `teleports`.

## Low coverage

Flags and verdict speak only for the floor a frame showed, so a map under `--min-coverage` is not checked, however clean its sweep. gs-map-convert's `map_queue.py done` refuses it too.

| `unseen` | Meaning | Fix |
| --- | --- | --- |
| `solid` | the point a metre above the floor is inside collision | the map: a collision box over a floor, or a nav baked where nothing stands |
| `alone` | open, but walls within 1.5 m nearly all around | the map: a sealed or cramped pocket the nav should not reach |
| `view` | in the open and reachable: the plan left it out | the roam: more `--max-frames`, or the planner |

## Flags

| Flag | Meaning |
| --- | --- |
| `no-material` | a surface with no material |
| `missing-texture-fallback` | an albedo texture with no file behind it (the generated grid stand-in) |
| `flat-colour-prop`, `flat-colour-surface` | no albedo texture at all, just a colour |
| `blue-flat-prop` | a flat prop or vehicle in blue (hue 185-265, saturation over 0.3): the "blue car" |
| `navy-wall` | a texture on a large surface whose 64x64 downscale is 8% or more dark navy or slate (hue 190-265, value under 0.45): the navy-hex wall |
| `bad-pick-texture` | a wall texture named like a known-bad pick (`Facade\d+`, `coral_fort_wall`) |
| `stretched-uv` | over a quarter of the surface's area has a UV-to-world anisotropy above 4 (collapsed UVs count). Triplanar materials are skipped |

`report.json` holds the coverage, counts per flag and each flag with its first sighting (node, frame, position, texture or colour). `ROAM {...}` lines in the capture log carry the same summary.

## The verdict

The judge reads the roam's sheets and clip. `tools/map_roam.sh` then writes `screenshots/map_roam/<map>/judge/verdict.json` with `asset` (`<pack>/<map>` from `MAP_ROAM_ASSET_PACK`, `--asset-pack` to change), `at`, and the roam report, so the verdict feeds the asset score as `tools/real_match.sh` does for weapons.

## Checking old content

The sweep reads whatever the map loads from `maps/imported_dm`. To see a pre-fix pack, point that (gitignored) link at a copy of the old pack directories; the shared packs are never touched.

## Original folders

`<id>_orig` folders (the unconverted original replayed on the converted roam's camera) are references: the sweep prints their flags and publish shows them as `before`, but the judge skips them and they never change the exit code.

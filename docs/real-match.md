<p align="right"><a href="../README.md">← Back to README</a></p>

# Real match

The shipped client playing a real map with bots, captured for the fresh visual judge ([visual-qa](visual-qa.md), [rubric](visual-judge-rubric.md)). One implementation for every game: `GSGameRealMatch` (`qa/gs_game_real_match.gd`, a `SceneTree`) and `tools/gs_game_real_match.sh`. Tool-only: no API level.

run GPU captures as gamedev: christian has no gpu-laptop key; check `gpu.sh queue` first

## What a game supplies

| File | What |
| --- | --- |
| `tools/real_match.gd` | `extends GSGameRealMatch`; overrides only the hooks below |
| `tools/real_match.sh` | `exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_real_match.sh" "$@"` |
| `tools/real_match_shot.sh` | `exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_visual_qa_shot.sh" --script tools/real_match.gd --out screenshots/real_match --fps 5 --keep '^REALMATCH \|real_match:' -- "$@"` (gpu.sh runs only a game's `tools/*.sh`). The `--fps 5` is overridden: `gs_game_visual_qa.sh` passes `--fps 60` after the `--` and the last one wins, so captures run at a fixed 60 fps |
| `tools/real_match.conf` | `REAL_MATCH_CLIPS` (default clips, `play` when the game has no weapons), `REAL_MATCH_NAME`, `REAL_MATCH_REPOS`, `REAL_MATCH_ASSET_PACK`, `REAL_MATCH_HUD=1` when the capture prints `REALMATCH` lines |

## Hooks

`_scene` (default: the main scene), `_default_modes`, `_default_clips`, `_scratch` (scratch settings), `_configure_client` (default sets `force_offline`, `mouse_capture_override`, `offline_bots`), `_mount_pack` (`--local-packs`), `_default_maps` (default: the client's `map_menu_rows()`), `_change_map` (default `change_from_menu`), `_apply_tier`, `_is_live` (default: `client.player` alive and `client.game.match_node` LIVE), `_ready_to_film` (default: `_is_live`; a game adds its own not-yet-playing phases, e.g. prop-hunt's blindfold), `_arm`, `_armed`, `_third_person`, `_check_hud`, `_drive`.

`_drive(me, i)` runs before every frame's shots. The default holds jump and any `*fire` action in bursts (`_drive_inputs`) and walks a route (`_steer`, `qa/gs_game_real_match_route.gd`): a path on the nav mesh under the player to a far, not-yet-visited point, or, with no mesh within 3 m, the most open heading of a 16-ray ring at chest height, each heading cut short at the first ledge (no floor within 1.5 m below), and a walk (nav mesh or ring) that finds no floor 1.2 m ahead stops and plans away (a platform's edge, a roof, a nav mesh baked over the sea). It turns the view with `gs_fps_look_left/right` toward the next waypoint, walks only when facing within 60 degrees, and when pressed into something for two frames backs off and plans away from it. A game with other controls (a vehicle, a plane) overrides `_drive`. Each clip prints `REALMATCH_ROUTE {source, travelled, replans, stuck}`; a clip with `stuck` > 2 or `travelled` near 0 is a driver problem, not an art one. Frames are only taken while `_ready_to_film()` holds: a loading cover or a pre-round phase mid-clip pauses the clip until it is ready again (fails after `LIVE_WAIT`).

Cameras (`qa/gs_game_real_match_camera.gd`): both outside views use a spring arm (a 0.3 m sphere cast from the player's chest toward each candidate spot, stopping 0.15 m short of any collider), then reject a spot within 0.3 m of, or behind, something drawn but not solid (another player's head, a tree crown; `RenderingServer` culling, so a no-op on the headless renderer), and a spot with no collider within 8 m below it (past the map's edge, over the sea). Behind-right tries behind-right and behind-left (the side last used first), keeping one the arm only pulls in (a doorway) rather than hopping, then above-behind, and the two spots in front only as a last resort; only a behind side is remembered between frames. Both outside views face the way the window camera looks, not the body's yaw; the opponent camera (the judge rubric's third view) always stays in the player's front hemisphere (`Placement.front_spots`, `in_front`): at eye height 3.5, 2.6, 1.9, then 1.4 m ahead, each swung 0, 25, 50 and 70 degrees to either side of his facing, then one raised spot (at most 35 degrees up). A wall ahead shortens the spot, it never sends the camera behind or overhead; last frame's offset is kept only while it is still in front, and both placements of a frame use the one facing read before the third-person toggle. Before the first frame a clip turns a player off any wall nearer than 1.2 m ahead (`_clear_start`) and waits, bounded, until the view is lit and still (`_settle`: mean colour steady over three samples; auto exposure and probes caught up). A spot with less than 0.8 m free on any side (a cliff, a slope under it) ranks below one with room, even when its arm is whole, so the camera does not press into terrain. Each frame glides half way from last frame's offset to the chosen one (`Placement.glide`, taken only when that spot is itself clear) so a side change is not a teleport; a player moved over 8 m (a fall into the kill plane, a respawn) is a cut and starts the cameras over. Either view whose arm still ends within 0.9 m of the chest (inside the head in a cabin or corridor) instead looks along the most open of 8 headings round the player (`widest`). `examples/headless_real_match_route.tscn` tests the route and the arm. A clip is 30 frames of about 0.3 s game time, encoded at `--encode-fps 4` (about 7 s) and 1280x720 by `gs_game_real_match.sh`. `--poi` overrides the opponent view with a close-up of a point. `_body_scale` (default 1.0) scales the behind-right and opponent camera distances for a truck or plane.

Both cameras remember last frame's offset and keep it (`choose`'s `prev_off`, hysteresis) while it is clear and within one tier of the best and within about 110 degrees of the planned heading, so a road hugging a cliff does not pop the camera between sides.

Frames: `<out>/<map>_<mode>_<tier>/_frames/<clip>/{f,t,o}_NNN.jpg`: the window itself (HUD as shipped), behind-right, opponent in front (both outside views are shot in third person, so they show the body and not a floating viewmodel). Args: `--maps --map-count --modes --tiers --weapons|--clips --bots --local-packs --poi --soak --soak-seed --melee-wait --melee-clips --out`.

**Melee clips**: a swing is still on its first frames one frame after the press, so the first-person shot of a melee clip (`--melee-clips`, default `knife`; or the `_is_melee(me, clip)` hook) waits `--melee-wait` seconds (default 0.12, 0 turns it off, no upper limit) after the inputs are driven. Before this the frame caught the hand at rest and the judge reported "the knife never attacks".

## The first-person burst

One frame a press (about 4 a second) shows a 0.36 s knife swing as a single still, and the judge called it "a pose" or "a flip" (FC footage, 2026-12-17). So on the first press of a burst action (`fire`, `reload`, `bash`, `melee`, `attack`, matched by suffix) in a burst clip, the capture films the next `--burst-frames` (36) frames at `--burst-fps` (60) of game time into `_frames/<clip>/burst_NNN/b_NNN.jpg` plus `burst.json`, up to `--burst-count` (2) presses a clip. It does this by setting `Engine.time_scale` so one drawn frame is one burst step (`qa/gs_game_real_match_burst.gd`); at the fixed 60 fps the scale is 1 and every drawn frame is a step; on a slower run (a fixed fps below 60, or unfixed) physics runs scaled too, and both the time scale and `max_physics_steps_per_frame` are restored. The swing replaces the melee wait for that frame.

- Clips: `--burst-clips` (default `knife`; `all`; `none` turns it off), or the `_is_burst_clip(me, clip)` hook. `gs_game_real_match.sh` takes `--burst-clips`/`REAL_MATCH_BURST_CLIPS` and passes `--burst-count|--burst-frames|--burst-fps` through.
- Each burst prints `REALMATCH_BURST {...}` (frames, saved, span, gap_min, gap_max, scale). `tools/gs_game_burst_gate.py` fails the run when a burst has fewer than 30 frames, fewer saved than shot, a span under 0.45 s, a gap over two steps, a one-frame full-screen flash (`flash`: a frame whose mean luminance, shrunk to 32x18, jumps at least 0.15 from both neighbours the same way; FC's knife burst had a whole grey frame at +200 ms), or a filmed burst clip has no burst.
- The shot tool makes `<clip>_burst<P>_sheet.png` (6 columns, each cell labelled with the ms since the press), and the judge copies and reads it as a 60 fps filmstrip to rate the motion.
- Suite: `examples/headless_real_match_burst.tscn`.

## Script-error gate

Any `SCRIPT ERROR:` line in `capture.log` fails the run (exit 1), with or without the judge; the ten most frequent are printed with their counts. A match that raises errors is a broken game even when every frame looks right.

## Arms gate

Two real-match defects passed every LLM judge because a capture held one weapon for one clip: arms that grew a little on every weapon swap until a glove filled the screen (FC's derringer, slot 2), and a giant glove over half the view with the LMG. The arms gate is a deterministic check that runs on every first-person frame, before any judge sees a frame (`qa/gs_game_arms_gate.gd`, run by `qa/gs_game_real_match_arms.gd`).

| Measure | Fails when | Limit (env, 0 = off) |
| --- | --- | --- |
| coverage | the view model and arms cover more of the view than the limit. On a GPU this is measured in pixels (the frame with the layer, without it, and with it again to mask flicker, with the tree paused); headless it is a 64x36 ray grid against the meshes and the skinned bones | 35% (`GS_ARMS_MAX_COVERAGE`), 35% aiming (`GS_ARMS_MAX_COVERAGE_ADS`) |
| near plane | too much of the view is drawn within `GS_ARMS_NEAR_M` (0.08 m) of the eye. A rigid mesh counts here by its triangles, not its box (a gun's box can hold the eye while no part of it comes close) | 5% (`GS_ARMS_MAX_NEAR`) |
| drift | the layer's mesh scale, bone scale or bone reach moved from this weapon's first draw in the run, after dividing out the hands' own lens (the X and Y scale `GSViewLens` gives a view model with `hands_fov` under the camera, which follows an aiming zoom) and the pull of any ancestor with `world_pull_share()` (a view model pulled out of a wall is scaled about the eye and keeps its pixels) | 15% (`GS_ARMS_MAX_DRIFT`) |
| visible | the held weapon has no mesh on screen (not checked while aiming through a scope) | always on |
| hands | an aimed frame, not through a scope, where the arms (`_arms_nodes()`) cover less of the view than the limit: hidden or off screen | 0.5% (`GS_ARMS_MIN_HANDS_ADS`) |

Every measured frame prints `REALMATCH_ARMS {item, clip, frame, slot, weapon, how, stance, ads, coverage, geo_coverage, pixel_coverage, near, min_depth, drift, drift_key, visible, hands, scoped, ok, why}`. `ads` is the soak's held aim or the view model's own aim blend (`_aim_fraction` at 0.95 or more), so an action clip's aimed frames count. A failing frame counts as a capture error, and its `why` names the slot, the weapon and the value, for example `slot 5 lmg: view model covers 52% of the view (max 35%)`. `GS_ARMS_PIXELS=0` skips the pixel pass.

**The swap soak** (`--soak N`, or `REAL_MATCH_SOAK=N` in `real_match.conf`; `--soak-seed N` replays an order) adds a `swap_soak` clip. It makes N swaps in a random order between the weapons in `_swap_weapons()`, never the same weapon twice running. About one swap in five comes right after a reload starts, and one in five interrupts another weapon's draw. Each swap gets a random stance (stand, crouch or sprint) and aim on or off, then 1.2 s of walking and one frame. The `how` field records how each swap began. Use 20 or more swaps: `gs_game_real_match.sh` then requires at least 20 measured swaps (`gs_game_arms_gate.py --soak-min`).

Hooks for the soak: `_view_model_nodes` (default: the client's `view_model` and `view_arms`), `_arms_nodes`, `_draws_weapon`, `_swap_weapons` (default: the clips), `_swap_to(me, weapon)` (default `_arm`), `_held_weapon`, `_weapon_slot`. A game whose swap is a key press overrides `_swap_to` to press it, so the real draw path runs.

Wiring: `gs_game_real_match.sh` runs `tools/gs_game_arms_gate.py` on the capture log after the HUD check, so the run fails on an arms failure. `gs_game_visual_judge.sh` runs the same script on `capture.log` before the GPU check and before any judge. On a failure it files `vj-<game>-arms-gate` (the one separate key; every other defect is a note on `vj-<game>`, category first) through the `--give-up` path and exits 3; with `VISUAL_JUDGE_ARMS_FILE=0` it exits 1 and files nothing. **No measured frame is a failure, not a pass.** With no `REALMATCH_ARMS` line for the clips asked about, `gs_game_arms_gate.py` exits 4 and the judge exits 4 before any pack is built, with no verdict and nothing filed: that is a capture that was not set up, not an art defect. A capture with no first-person layer says so: `--no-arms` (or `VISUAL_JUDGE_ARMS=0`, or `--lab`) on the judge, `REAL_MATCH_ARMS=0` in a game's `real_match.conf`, `--allow-none` on the gate itself. `gs_game_real_match.sh` also stops before the judge when the capture log has no `VISUALQA_DONE`. `--arms-only` (used for `swap_soak`) runs the gate with no judge. The suite is `examples/headless_arms_gate.tscn`.

**Headless soak suite**: `qa/gs_game_arms_soak_suite.gd` runs the game's own `tools/real_match.gd` headless in a child process with only the `swap_soak` clip and `REAL_MATCH_SOAK` swaps (at least 20), so every pre-push gate soaks the game's real loadout and real `_swap_to` path. It checks geometry only (coverage, near plane, drift, visible); pixels stay with the GPU capture. A game wires it with `examples/headless_arms_soak.tscn` (root node, this script) and `headless_arms_soak` in `game.sh` SUITES; `-- --soak-seed=N` replays an order.

FC is the first user (`game-fatal-contact/tools/real_match.gd`; its docs/real-match-review.md covers the HUD-name check).

## Menu background stills

The start menu's background is a still of each game's own live match. `tools/menu_background_shot.sh` in a game (a two-line preset of
`gs_game_menu_background_shot.sh`) boots the same client the real match does, offline with bots, and runs the harness with
`--background`: a spectator camera, no HUD, no name tags, no view model. It runs on a GPU box:

```bash
SHOT_DIR=$PWD gs-bootstrap/tools/gpu.sh shot <game> xvfb-run -a bash tools/menu_background_shot.sh [--maps=<id>,<id>]
```

| Flag | Default | What it does |
|---|---|---|
| `--background=N` | 30 | Stills saved per map; 0 turns the mode off |
| `--background-warmup=S` | 15 | Seconds of play before the first try |
| `--background-interval=S` | 1.5 | Seconds of play between tries |
| `--background-limit=S` | 180 | Most seconds spent per map; 0 = unlimited |
| `--background-distance=X` | 1 | Stretches the camera spots, for subjects far bigger than a player |

Frames land in `screenshots/menu_background/<item>/bg_<score>_<n>.png`. The score (players in view and open room) only sorts them:
a person picks the frame, scales it to 1920x1080 JPG and puts it in gs-server-deploy `client/backgrounds/<slug>.jpg`.

`--maps` needs a map picker, or a `_change_map()` override in the game's `real_match.gd`. A game without the harness writes its own `tools/menu_background.gd`, which the preset prefers. Hooks: `_background_actors()` (who
may be framed) and `_background_hide()` (what is not drawn).

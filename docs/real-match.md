# Real match

The shipped client playing a real map with bots, captured for the fresh visual judge ([visual-qa](visual-qa.md), [rubric](visual-judge-rubric.md)). One implementation for every game: `GSGameRealMatch` (`qa/gs_game_real_match.gd`, a `SceneTree`) and `tools/gs_game_real_match.sh`. Tool-only: no API level.

run GPU captures as gamedev: christian has no gpu-laptop key; check `gpu.sh queue` first

## What a game supplies

| File | What |
| --- | --- |
| `tools/real_match.gd` | `extends GSGameRealMatch`; overrides only the hooks below |
| `tools/real_match.sh` | `exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_real_match.sh" "$@"` |
| `tools/real_match_shot.sh` | `exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_visual_qa_shot.sh" --script tools/real_match.gd --out screenshots/real_match --fps 5 --keep '^REALMATCH \|real_match:' -- "$@"` (gpu.sh runs only a game's `tools/*.sh`) |
| `tools/real_match.conf` | `REAL_MATCH_CLIPS` (default clips, `play` when the game has no weapons), `REAL_MATCH_NAME`, `REAL_MATCH_REPOS`, `REAL_MATCH_ASSET_PACK`, `REAL_MATCH_HUD=1` when the capture prints `REALMATCH` lines |

## Hooks

`_scene` (default: the main scene), `_default_modes`, `_default_clips`, `_scratch` (scratch settings), `_configure_client` (default sets `force_offline`, `mouse_capture_override`, `offline_bots`), `_mount_pack` (`--local-packs`), `_default_maps` (default: the client's `map_menu_rows()`), `_change_map` (default `change_from_menu`), `_apply_tier`, `_is_live` (default: `client.player` alive and `client.game.match_node` LIVE), `_ready_to_film` (default: `_is_live`; a game adds its own not-yet-playing phases, e.g. prop-hunt's blindfold), `_arm`, `_armed`, `_third_person`, `_check_hud`, `_drive`.

`_drive(me, i)` runs before every frame's shots. The default holds jump and any `*fire` action in bursts (`_drive_inputs`) and walks a route (`_steer`, `qa/gs_game_real_match_route.gd`): a path on the nav mesh under the player to a far, not-yet-visited point, or, with no mesh within 3 m, the most open heading of a 16-ray ring at chest height, each heading cut short at the first ledge (no floor within 1.5 m below), and a walk (nav mesh or ring) that finds no floor 1.2 m ahead stops and plans away (a platform's edge, a roof, a nav mesh baked over the sea). It turns the view with `gs_fps_look_left/right` toward the next waypoint, walks only when facing within 60 degrees, and when pressed into something for two frames backs off and plans away from it. A game with other controls (a vehicle, a plane) overrides `_drive`. Each clip prints `REALMATCH_ROUTE {source, travelled, replans, stuck}`; a clip with `stuck` > 2 or `travelled` near 0 is a driver problem, not an art one. Frames are only taken while `_ready_to_film()` holds: a loading cover or a pre-round phase mid-clip pauses the clip until it is ready again (fails after `LIVE_WAIT`).

Cameras (`qa/gs_game_real_match_camera.gd`): both outside views use a spring arm (a 0.3 m sphere cast from the player's chest toward each candidate spot, stopping 0.15 m short of any collider), then reject a spot within 0.3 m of, or behind, something drawn but not solid (another player's head, a tree crown; `RenderingServer` culling, so a no-op on the headless renderer), and a spot with no collider within 8 m below it (past the map's edge, over the sea). Behind-right tries behind-right and behind-left (the side last used first), keeping one the arm only pulls in (a doorway) rather than hopping, then above-behind, and the two spots in front only as a last resort; only a behind side is remembered between frames. Both outside views face the way the window camera looks, not the body's yaw; the opponent camera (the judge rubric's third view) stands 3.5 m in front at head height facing the player, tries five yaws (straight, then 25 and 50 degrees aside, last frame's yaw first), the same raised to 2.6 m, then above-behind when boxed in. Either view whose arm still ends within 0.9 m of the chest (inside the head in a cabin or corridor) instead looks along the most open of 8 headings round the player (`widest`). `examples/headless_real_match_route.tscn` tests the route and the arm. A clip is 30 frames of about 0.3 s game time, encoded at `--encode-fps 4` (about 7 s) and 1280x720 by `gs_game_real_match.sh`. `--poi` overrides the opponent view with a close-up of a point. `_body_scale` (default 1.0) scales the behind-right and opponent camera distances for a truck or plane.

Frames: `<out>/<map>_<mode>_<tier>/_frames/<clip>/{f,t,o}_NNN.jpg`: the window itself (HUD as shipped), behind-right, opponent in front (both outside views are shot in third person, so they show the body and not a floating viewmodel). Args: `--maps --map-count --modes --tiers --weapons|--clips --bots --local-packs --poi --out`.

FC is the first user (`game-fatal-contact/tools/real_match.gd`; its docs/real-match-review.md covers the HUD-name check).

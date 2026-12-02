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

`_scene` (default: the main scene), `_default_modes`, `_default_clips`, `_scratch` (scratch settings), `_configure_client` (default sets `force_offline`, `mouse_capture_override`, `offline_bots`), `_mount_pack` (`--local-packs`), `_default_maps` (default: the client's `map_menu_rows()`), `_change_map` (default `change_from_menu`), `_apply_tier`, `_is_live` (default: `client.player` alive and `client.game.match_node` LIVE), `_arm`, `_armed`, `_third_person`, `_check_hud`, `_drive`.

`_drive(me, i)` runs before every frame's shots. The default holds `gs_fps_forward`, sweeps strafe and look, taps jump and holds any `*fire` action in bursts (by whichever the InputMap has); a game with other controls (a vehicle, a plane) overrides it. A clip is 30 frames of about 0.3 s game time, encoded at `--encode-fps 4` (about 7 s) and 1280x720 by `gs_game_real_match.sh`. The overview camera hangs above-behind the player, not over the whole map; `--poi` still overrides it. `_body_scale` (default 1.0) scales the behind-right and overview camera distances for a truck or plane.

Frames: `<out>/<map>_<mode>_<tier>/_frames/<clip>/{f,t,o}_NNN.jpg`: the window itself (HUD as shipped), behind-right, player overview. Args: `--maps --map-count --modes --tiers --weapons|--clips --bots --local-packs --poi --out`.

FC is the first user (`game-fatal-contact/tools/real_match.gd`; its docs/real-match-review.md covers the HUD-name check).

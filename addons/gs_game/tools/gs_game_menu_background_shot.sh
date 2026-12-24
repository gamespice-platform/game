#!/usr/bin/env bash
# Start-menu background stills (docs/real-match.md#menu-background-stills): the game's real-match capture with a HUD-less spectator
# camera, 1920x1080 PNGs under screenshots/menu_background/<item>/bg_<score>_<n>.png. A game's tools/menu_background_shot.sh is
#   exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_menu_background_shot.sh" --maps=<map> "$@"
# and runs on a GPU box: gs-bootstrap/tools/gpu.sh shot <project> tools/menu_background_shot.sh
# Arguments go to the capture script (--flag=value; a later one wins): --maps --bots --background N --background-interval S
# --background-limit S --background-distance X. The script is tools/menu_background.gd when the game has one, else tools/real_match.gd.
set -euo pipefail
cd "$(dirname "$0")/../../.."
script=tools/menu_background.gd
[[ -f $script ]] || script=tools/real_match.gd
exec bash addons/gs_game/tools/gs_game_visual_qa_shot.sh --script "$script" --out screenshots/menu_background --size 1920x1080 \
  --fps 10 --keep '^REALMATCH_BG|real_match:' --timeout 1200 -- --background=30 --tiers=default --bots=16 "$@"

#!/usr/bin/env bash
# Frames of a game's in-game map editor (F9): the real client offline, the editor driven by real key and mouse events,
# PNGs in screenshots/map_edit/ (1_play, 2_edit_on, 3_spawn, 4_weapon, 5_zone, 6_final). A game's tools/map_edit_shot.sh execs this
# (gpu.sh only runs tools/*.sh):
#   exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_map_edit_shot.sh" "$@"
#
#   tools/map_edit_shot.sh                           main scene, 1280x720
#   tools/map_edit_shot.sh --scene=res://game/fc.tscn --out=res://screenshots/fc_edit --set=map=dm_box
#   ../gs-bootstrap/tools/gpu.sh shot <project> tools/map_edit_shot.sh   on a GPU box
# Needs a display: --headless gives a null renderer. Options: see gs_game_map_edit_shot.gd.
set -euo pipefail
cd "$(dirname "$0")/../../.."
res=${RESOLUTION:-1280x720}
args=()
for a in "$@"; do
  case $a in
    --size=*) res=${a#--size=}; args+=("$a") ;;
    *) args+=("$a") ;;
  esac
done
exec xvfb-run -a -s "-screen 0 ${res}x24" godot --path . --resolution "$res" ${RENDERER:+--rendering-method "$RENDERER"} \
  --script res://addons/gs_game/tools/gs_game_map_edit_shot.gd -- "${args[@]}"

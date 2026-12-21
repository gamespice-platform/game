#!/usr/bin/env bash
# Frames of GSGameMapEditMode's world-doc editor (Shift+F9) on the suite's fixture world, PNGs in screenshots/map_world_edit/
# (1_open, 2_select, 3_place_tags, 4_check, 5_details, 6_all). Needs a display; heavy routes tools/*_shot.sh to a GPU box:
#   sudo -u gamedev heavy -- timeout 900 tools/map_world_edit_shot.sh
set -euo pipefail
cd "$(dirname "$0")/.."
res=${RESOLUTION:-1920x1080}
exec xvfb-run -a -s "-screen 0 ${res}x24" godot --path . --resolution "$res" ${RENDERER:+--rendering-method "$RENDERER"} \
  --script res://tools/map_world_edit_shot.gd

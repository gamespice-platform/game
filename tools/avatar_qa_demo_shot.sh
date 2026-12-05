#!/usr/bin/env bash
# The avatar QA demo capture (examples/avatar_qa_demo.gd), the end-to-end proof of gs_game_qa_nightly.sh: gpu.sh runs only tools/*.sh.
exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_visual_qa_shot.sh" --script examples/avatar_qa_demo.gd -- "$@"

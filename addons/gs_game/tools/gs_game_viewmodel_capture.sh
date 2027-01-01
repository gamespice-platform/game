#!/usr/bin/env bash
# First-person view model captures (docs/viewmodel-capture.md), from the game checkout or a ~/wt worktree, as gamedev:
# routes the game's shot wrapper to a GPU box through the visual QA driver (never llvmpipe), then writes manifest.json.
#   gs_game_viewmodel_capture.sh --shot tools/<name>_shot.sh --game ID [--out DIR] [--only a,b] [--timeout S]
# A --only run keeps every other weapon's clips and manifest entries.
set -euo pipefail
shot= game= out=screenshots/viewmodel only= limit=5400
while (($#)); do
  case $1 in
    --shot) shot=$2; shift 2 ;;
    --game) game=$2; shift 2 ;;
    --out) out=$2; shift 2 ;;
    --only) only=$2; shift 2 ;;
    --timeout) limit=$2; shift 2 ;;
    *) echo "gs_game_viewmodel_capture.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ -n $shot && -n $game ]] || { echo "gs_game_viewmodel_capture.sh: --shot and --game are required" >&2; exit 2; }
extra=()
[[ -z $only ]] || extra=(--only "$only")
rc=0
bash addons/gs_game/tools/gs_game_visual_qa.sh --shot "$shot" --out "$out" --fps 30 --fresh "${only:-all}" --no-report \
  --require-gpu --timeout "$limit" -- "${extra[@]}" || rc=$?
# A tree made from a release bundle has no git history; whoever made it names the release in .capture_build.
build=$(cat .capture_build 2> /dev/null || git -c safe.directory='*' describe --tags --always 2> /dev/null || true)
sim=$(cut -d' ' -f1 addons/gs_sim/bin/.natives-linux-x86_64 2> /dev/null || true)
python3 -I addons/gs_game/tools/gs_game_viewmodel_manifest.py "$out" "$game" "$build${sim:+, gs-sim $sim}"
exit $rc

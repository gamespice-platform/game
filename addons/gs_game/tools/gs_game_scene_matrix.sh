#!/usr/bin/env bash
# The scene matrix gate (docs/visual-qa.md#the-scene-matrix), from a game root: runs each capture scene in the preset with
# --list (headless, no stage, no frames) into .godot/scene_matrix/plans/, then gs_game_scene_matrix.py over those plans.
#   bash addons/gs_game/tools/gs_game_scene_matrix.sh [--preset tools/scene_matrix.preset.json] [--no-run] [-- <py args>]
# --no-run reuses the plans already there. Exit: 2 a bad preset, else 3 when a scene's --list failed (its pairs then read as
# missing, so 3 wins over 1), else the python's (0 covered, 1 a pair has no scene). GS_SCENE_MATRIX_TIMEOUT (s, default 900:
# heavy may offload a --list to the build VM, which uploads and imports the tree first; 0 = no limit).
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
preset=tools/scene_matrix.preset.json
run=1
while [ $# -gt 0 ]; do
  case $1 in
    --preset) preset=$2; shift 2 ;;
    --no-run) run=0; shift ;;
    --) shift; break ;;
    *) echo "gs_game_scene_matrix.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
[ -f "$preset" ] || { echo "gs_game_scene_matrix.sh: no preset $preset (run from the game root)" >&2; exit 2; }
plans=.godot/scene_matrix/plans
mkdir -p "$plans"
command -v godot > /dev/null || PATH=$HOME/bin:$HOME/.local/bin:/home/gamedev/bin:/home/gamedev/.local/bin:$PATH
read -r -a godot_cmd <<< "${GS_SCENE_MATRIX_GODOT:-godot}"
command -v heavy > /dev/null && [ -z "${GS_SCENE_MATRIX_GODOT:-}" ] && godot_cmd=(heavy --lane check -- godot)
rc=0
if [ "$run" = 1 ]; then
  rm -f "$plans"/*.log
  # Import once: every --list below would otherwise import the whole tree itself (a PH --list timed out doing that).
  timeout "${GS_SCENE_MATRIX_TIMEOUT:-900}" "${godot_cmd[@]}" --headless --path . --import < /dev/null > "$plans/_import.out" 2>&1 \
    || { echo "gs_game_scene_matrix.sh: import failed; tail of $plans/_import.out:" >&2; tail -n 15 "$plans/_import.out" >&2; }
  # Scenes with "list": false print their own lines in a real run; their "logs" globs are read instead.
  while IFS=$'\t' read -r script args; do
    log="$plans/$(basename "${script%.*}").log"
    # shellcheck disable=SC2086
    # </dev/null: an offloaded run goes over ssh, which would read the rest of the scene list from this loop's stdin.
    timeout "${GS_SCENE_MATRIX_TIMEOUT:-900}" "${godot_cmd[@]}" --headless --path . --script "res://$script" -- --list $args < /dev/null > "$log" 2>&1
    code=$?
    if [ $code -ne 0 ] || ! grep -q '^VISUALQA_PLAN {' "$log"; then
      echo "gs_game_scene_matrix.sh: $script --list exited $code with no plan; tail of $log:" >&2
      tail -n 15 "$log" >&2
      rc=3
    fi
  done < <(python3 -c 'import json,sys
for s in json.load(open(sys.argv[1])).get("scenes", []):
    if s.get("list", True):
        print(s["script"] + "\t" + " ".join(s.get("list_args", [])))' "$preset")
fi
logs=$(python3 -c 'import glob,json,sys
for s in json.load(open(sys.argv[1])).get("scenes", []):
    for g in ([s["logs"]] if isinstance(s.get("logs"), str) else s.get("logs", [])):
        print("\n".join(sorted(glob.glob(g))))' "$preset")
# shellcheck disable=SC2086
python3 "$here/gs_game_scene_matrix.py" --preset "$preset" --plans "$plans" $logs --report .godot/scene_matrix/report.md "$@"
py=$?
[ $py -eq 2 ] && exit 2
[ $rc -ne 0 ] && exit $rc
exit $py

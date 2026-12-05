#!/usr/bin/env bash
# The scheduled run of a game's avatar QA capture (docs/visual-qa.md, "Avatar, animation and view-model checks"): captures with
# gs_game_visual_qa.sh, writes <out>/qa_checks.json with gs_game_qa_results.py and posts its summary as a note on --item.
# Run it as gamedev from the game checkout (a Nightly script job does: sudo -u gamedev hv "$REPO" local bash THIS ...):
#   bash addons/gs_game/tools/gs_game_qa_nightly.sh --shot tools/avatar_qa_shot.sh --item ITEM [--out DIR] [--checks avatar_,smooth_,vm_]
#        [--no-ingest] [-- capture args]
# Exit 0 every check passed, 1 a check failed, a clip was skipped or the capture crashed, 2 usage, 75 skipped (no shot tool yet).
set -euo pipefail
cd "$(dirname "$0")/../../.."
here=addons/gs_game/tools
shot= item= out=screenshots/avatar_qa checks= ingest=1
while (($#)); do
  case $1 in
    --shot) shot=$2; shift 2 ;;
    --item) item=$2; shift 2 ;;
    --out) out=$2; shift 2 ;;
    --checks) checks=$2; shift 2 ;;
    --no-ingest) ingest=0; shift ;;
    --) shift; break ;;
    *) echo "gs_game_qa_nightly.sh: unknown option $1 (capture arguments go after --)" >&2; exit 2 ;;
  esac
done
[[ -n $item || $ingest == 0 ]] || { echo "gs_game_qa_nightly.sh: --item ITEM (or --no-ingest) is required" >&2; exit 2; }
# A game without the preset yet is a skip, not a failure: the schedule can be on before every game has one.
[[ -f $shot ]] || { echo "gs_game_qa_nightly.sh: no shot tool '$shot' in $PWD (skipped)" >&2; exit 75; }
rc=0
bash "$here/gs_game_visual_qa.sh" --shot "$shot" --out "$out" --fresh all --no-report -- "$@" || rc=$?
args=("$out/capture.log" --out "$out/qa_checks.json" --label "$(basename "$PWD") $(git rev-parse --short HEAD 2>/dev/null || echo '?')")
[[ -n $checks ]] && args+=(--checks "$checks")
[[ $ingest == 1 ]] && args+=(--ingest "$item")
qrc=0
python3 "$here/gs_game_qa_results.py" "${args[@]}" || qrc=$?
# No verdict lines: a crashed capture is a failure, a clean one with nothing planned a skip.
if ((qrc == 2)); then
  echo "gs_game_qa_nightly.sh: no verdict lines (capture exit $rc), see $out/capture.log" >&2
  ((rc == 0)) && exit 75
  exit 1
fi
((qrc != 0)) && exit 1
exit $(( rc == 0 ? 0 : 1 ))

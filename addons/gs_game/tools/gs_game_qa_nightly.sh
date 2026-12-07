#!/usr/bin/env bash
# The scheduled run of a game's avatar QA capture (docs/visual-qa.md, "Avatar, animation and view-model checks"): captures with
# gs_game_visual_qa.sh, writes <out>/qa_checks.json with gs_game_qa_results.py and posts its summary as a note on --item.
# Run it as gamedev from the game checkout (a Nightly script job does: sudo -u gamedev hv "$REPO" local bash THIS ...):
#   bash addons/gs_game/tools/gs_game_qa_nightly.sh --shot tools/avatar_qa_shot.sh --item ITEM [--out DIR] [--checks avatar_,smooth_,vm_]
#        [--no-ingest] [-- capture args]
# A full pass outruns one capture (the unsharded ZZ run was 570 clips: past the 3500 s capture timeout and heavy's 45 min cap, it
# ended on llvmpipe), so a schedule runs it in shards, each its own heavy job on a GPU box (never llvmpipe), and aggregates:
#   ... --out DIR --reset                                  forget the old shards
#   ... --out DIR --shard NAME -- capture args             one shard into DIR/shards/NAME; exit 0, 1 clips failed, 3 the capture
#                                                          gave no verdict or timed out (infrastructure), 76 no GPU box took it
#   ... --boxes "staging staging02"                        (with --shard) the GPU box order for this shard, to run two lanes at once
#   ... --out DIR --aggregate [--expect N] [--item ITEM]   judge every shard's verdicts, write DIR/qa_checks.json, post the note;
#                                                          exit 1 only for failing or skipped clips, 3 when fewer than N shards ran
# The game's tools/avatar_qa_shards.sh prints one shard per line: NAME then its capture arguments (see that file).
# Exit 0 every check passed, 1 a check failed, a clip was skipped or the capture crashed, 2 usage, 75 skipped (no shot tool yet).
set -euo pipefail
cd "$(dirname "$0")/../../.."
here=addons/gs_game/tools
shot= item= out=screenshots/avatar_qa checks= ingest=1 mode=all shard= expect=0 boxes=
while (($#)); do
  case $1 in
    --shot) shot=$2; shift 2 ;;
    --item) item=$2; shift 2 ;;
    --out) out=$2; shift 2 ;;
    --checks) checks=$2; shift 2 ;;
    --no-ingest) ingest=0; shift ;;
    --reset) mode=reset; shift ;;
    --shard) mode=shard; shard=$2; shift 2 ;;
    --aggregate) mode=aggregate; shift ;;
    --expect) expect=$2; shift 2 ;;
    --boxes) boxes=$2; shift 2 ;;
    --) shift; break ;;
    *) echo "gs_game_qa_nightly.sh: unknown option $1 (capture arguments go after --)" >&2; exit 2 ;;
  esac
done
[[ -n $item || $ingest == 0 ]] || { echo "gs_game_qa_nightly.sh: --item ITEM (or --no-ingest) is required" >&2; exit 2; }
# A game without the preset yet is a skip, not a failure: the schedule can be on before every game has one.
[[ -f $shot ]] || { echo "gs_game_qa_nightly.sh: no shot tool '$shot' in $PWD (skipped)" >&2; exit 75; }
if [[ $mode == reset ]]; then rm -rf "$out/shards"; exit 0; fi
if [[ $mode == shard ]]; then
  [[ $shard =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "gs_game_qa_nightly.sh: bad shard name '$shard'" >&2; exit 2; }
  sdir=$out/shards/$shard
  rc=0
  # staging02 (RTX 2070) first, the shared laptop second; --require-gpu: no box means exit 76, never llvmpipe.
  GPU_SHOT_BOXES=${boxes:-${GPU_SHOT_BOXES:-staging02 staging}} bash "$here/gs_game_visual_qa.sh" --shot "$shot" --out "$sdir" --fresh all --no-report --require-gpu -- "$@" || rc=$?
  ((rc == 76)) && exit 76
  verdicts=$(grep -c '^VISUALQA {' "$sdir/capture.log" 2> /dev/null || true)
  # A timeout (124) or a crash leaves clips unjudged that the aggregate cannot know are missing: infrastructure, not a finding.
  if ((rc == 124 || ${verdicts:-0} == 0)); then
    echo "gs_game_qa_nightly.sh: shard $shard: capture exit $rc, ${verdicts:-0} verdict lines, see $sdir/capture.log" >&2
    exit 3
  fi
  exit $((rc == 0 ? 0 : 1))
fi
if [[ $mode == aggregate ]]; then
  logs=()
  for d in "$out"/shards/*/; do [[ -f $d/capture.log ]] && logs+=("$d/capture.log"); done
  ((${#logs[@]} > 0)) || { echo "gs_game_qa_nightly.sh: no shard logs under $out/shards" >&2; exit 75; }
  if ((expect > 0 && ${#logs[@]} < expect)); then
    echo "gs_game_qa_nightly.sh: only ${#logs[@]} of $expect shards ran" >&2
    exit 3
  fi
  args=("${logs[@]}" --out "$out/qa_checks.json" --label "$(basename "$PWD") $(git rev-parse --short HEAD 2>/dev/null || echo '?') (${#logs[@]} shards)")
  [[ -n $checks ]] && args+=(--checks "$checks")
  [[ $ingest == 1 ]] && args+=(--ingest "$item")
  qrc=0
  python3 "$here/gs_game_qa_results.py" "${args[@]}" || qrc=$?
  ((qrc == 2)) && { echo "gs_game_qa_nightly.sh: no verdict lines in any shard" >&2; exit 3; }
  exit $((qrc == 0 ? 0 : 1))
fi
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

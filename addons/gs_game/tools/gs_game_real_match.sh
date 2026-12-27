#!/usr/bin/env bash
# The real-match review every game shares (docs/real-match.md): captures the shipped client on real maps with bots on a GPU box, fails on any
# HUD-vs-drawn mismatch the game's capture reports, then runs the fresh-judge loop per clip and writes
# screenshots/real_match/<item>/<clip>/judge/verdict.json. A game's tools/real_match.sh is `exec bash addons/gs_game/tools/gs_game_real_match.sh "$@"`;
# its tools/real_match.conf (sourced) sets:
#   REAL_MATCH_CLIPS=pistol,rifle     default clip list (weapon ids), or "play" for a game with none
#   REAL_MATCH_NAME="the real FC client"   subject wording        REAL_MATCH_REPOS=game-x,pack-y   judge --repos
#   REAL_MATCH_ASSET_PACK=fc-weapons       judge --asset-pack (optional)
#   REAL_MATCH_HUD=1                       the capture prints REALMATCH lines that must all be ok (default 0)
#   REAL_MATCH_SOAK=24                     swaps in the weapon-swap soak clip, swap_soak (default 0: none; the arms gate needs >= 20)
#   REAL_MATCH_BURST_CLIPS=knife,sniper    clips whose first presses get a 60 fps first-person burst (default: the capture's, knife;
#                                          "none" turns it off); each burst becomes <clip>_burst<P>_sheet.png for the judge
#   REAL_MATCH_ARMS=0                      the game draws no first-person view model, so no arms frame is expected (default 1)
# A capture that never finished (no VISUALQA_DONE line: a half-imported project, a crash, a timeout) fails here, unjudged.
# Every first-person frame is measured by the arms gate (docs/real-match.md, "Arms gate"); any frame over a limit, or none measured, fails the run
# before any judge, and the soak clip is gated by it alone (no judge). Every burst clip filmed must have whole bursts (gs_game_burst_gate.py:
# >= 30 frames over >= 0.45 s of game time) or the run fails before any judge too.
# Run as gamedev from the checkout or a ~/wt worktree:
#   tools/real_match.sh [--maps a,b] [--map-count 2] [--modes m,m] [--tiers default,low] [--weapons w,w] [--bots N] [--poi x,y,z|NAME[#N]]
#        [--local-packs DIR] [--soak N] [--soak-seed N] [--burst-clips c,c|none] [--burst-count N] [--burst-frames N] [--burst-fps N]
#        [--no-capture] [--no-judge] [--review KEY]
# --local-packs DIR is copied to ./local_packs (gitignored, so the GPU box's sync carries it); the game's capture mounts each <id>/.
# Exit: 0 every capture clean and every verdict production ready, 77 nothing captured because the project's import is incomplete, 1 otherwise.
set -uo pipefail
cd "$(dirname "$0")/../../.."
[[ -f tools/real_match.conf ]] && source tools/real_match.conf
out=screenshots/real_match
# Clips play at 4 fps (30 frames of ~0.3 s game time each = about 7 s of play), 1280x720 so the HUD text is legible after the judge's downscale.
cap=(--encode-fps 4 --size 1280x720) capture=1 judge=1 review= clips=${REAL_MATCH_CLIPS:-play}
name=${REAL_MATCH_NAME:-the game client}
soak=${REAL_MATCH_SOAK:-0} seed=0 bursts=${REAL_MATCH_BURST_CLIPS:-knife}
while (($#)); do
  case $1 in
    --maps | --map-count | --modes | --tiers | --poi | --bots) cap+=("$1=$2"); shift 2 ;;
    --weapons | --clips) clips=$2; cap+=("--weapons=$2"); shift 2 ;;
    --local-packs)
      [[ -d $2 ]] || { echo "real_match.sh: --local-packs $2 is not a directory" >&2; exit 2; }
      rm -rf local_packs && mkdir local_packs && cp -a "$2"/. local_packs/ || exit 2
      cap+=("$1=local_packs"); shift 2 ;;
    --soak) soak=$2; shift 2 ;;
    --burst-clips) bursts=$2; shift 2 ;;
    --burst-count | --burst-frames | --burst-fps) cap+=("$1=$2"); shift 2 ;;
    --soak-seed) seed=$2; shift 2 ;;
    --no-capture) capture=0; shift ;;
    --no-judge) judge=0; shift ;;
    --review) review=$2; shift 2 ;;
    *) echo "real_match.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
rc=0
if ((soak > 0)); then
  cap+=("--soak=$soak")
  ((seed == 0)) || cap+=("--soak-seed=$seed")
  clips+=,swap_soak
fi
[[ $bursts == none ]] && bursts=
cap+=("--burst-clips=$bursts")
if ((capture)); then
  bash addons/gs_game/tools/gs_game_visual_qa.sh --shot tools/real_match_shot.sh --out "$out" --fresh all --no-report -- "${cap[@]}" || rc=$?
  # 77: the box refused to render on an incomplete import (gs_game_import_ready.py). No frame exists, so no gate or judge runs.
  if ((rc == 77)); then
    grep '^gs_game_import_ready.py: ' "$out/capture.log" >&2 || true
    echo "real_match.sh: REFUSED: no frames were captured, the project's import on the box is incomplete; run again to resume it" >&2
    exit 77
  fi
  ((rc == 0)) || rc=1
fi
log=$out/capture.log
grep -q '^VISUALQA_DONE' "$log" 2> /dev/null || {
  echo "real_match.sh: the capture never finished (no VISUALQA_DONE in $log): nothing gated or judged" >&2
  grep -A5 '^VISUALQA_SETUP_FAILED' "$log" 2> /dev/null >&2
  exit 1
}
if [[ ${REAL_MATCH_HUD:-0} == 1 ]]; then
  bad=$(grep -c '^REALMATCH .*"ok":false' "$log" 2> /dev/null || true)
  total=$(grep -c '^REALMATCH ' "$log" 2> /dev/null || true)
  echo "real_match.sh: HUD name against drawn model: ${total:-0} checked, ${bad:-0} mismatched"
  grep '^REALMATCH .*"ok":false' "$log" 2> /dev/null | cut -c1-300
  ((${bad:-0} == 0 && ${total:-0} > 0)) || rc=1
fi
# The script-error gate: a capture that finishes with script errors played a broken game, whatever its frames show.
errors=$(grep -c 'SCRIPT ERROR:' "$log" 2> /dev/null || true)
echo "real_match.sh: script errors in the match: ${errors:-0}"
if ((${errors:-0} > 0)); then
  grep -o 'SCRIPT ERROR:.*' "$log" | sort | uniq -c | sort -rn | head -10 | cut -c1-300
  rc=1
fi
# The arms gate (deterministic): every measured first-person frame within its limits, and the soak's swaps all made.
min=()
export VISUAL_JUDGE_ARMS=${REAL_MATCH_ARMS:-1}
[[ $VISUAL_JUDGE_ARMS == 0 ]] && min+=(--allow-none)
((soak > 0)) && min+=(--soak-min "$((soak < 20 ? soak : 20))")
python3 addons/gs_game/tools/gs_game_arms_gate.py "${min[@]}" "$log" || rc=1
# The burst gate: every burst clip filmed has whole 60 fps bursts of its presses (the judge rates the swing from their sheets).
[[ -z $bursts ]] || python3 addons/gs_game/tools/gs_game_burst_gate.py --clips "$bursts" "$log" || rc=1
((judge)) || exit "$rc"
extra=()
[[ -n ${REAL_MATCH_REPOS:-} ]] && extra+=(--repos "$REAL_MATCH_REPOS")
[[ -n ${REAL_MATCH_ASSET_PACK:-} ]] && extra+=(--asset-pack "$REAL_MATCH_ASSET_PACK")
for dir in "$out"/*/; do
  item=$(basename "$dir")
  for mp4 in "$dir"*.mp4; do
    [[ -f $mp4 ]] || continue
    w=$(basename "$mp4" .mp4)
    [[ ,$clips, == *,"$w",* ]] || continue
    # The soak's frames are for the arms gate, not the judge: the judge script still files its defects in Nightly.
    only=()
    [[ $w == swap_soak ]] && only=(--arms-only)
    bash addons/gs_game/tools/gs_game_visual_judge.sh --clips "$out" --only "$item" --anims "$w" --out "$dir$w/judge" "${only[@]}" \
      --subject "$name playing $item ($w): first person (HUD as shipped), behind-right, an opponent standing in front looking back at the player" "${extra[@]}"
    j=$?
    verdict=wrong
    ((j == 0)) && verdict=good
    echo "real_match.sh: $item $w judge exit $j ($verdict)"
    ((j == 0)) || rc=1
    [[ -z $review || $w == swap_soak ]] || ((j > 1)) || nightly review verdict "$review" "$w@$item" "$verdict" --note "judge exit $j, $dir$w/judge/verdict.json" || true
  done
done
exit "$rc"

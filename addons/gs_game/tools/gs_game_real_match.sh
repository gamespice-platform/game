#!/usr/bin/env bash
# The real-match review every game shares (docs/real-match.md): captures the shipped client on real maps with bots on a GPU box, fails on any
# HUD-vs-drawn mismatch the game's capture reports, then runs the fresh-judge loop per clip and writes
# screenshots/real_match/<item>/<clip>/judge/verdict.json. A game's tools/real_match.sh is `exec bash addons/gs_game/tools/gs_game_real_match.sh "$@"`;
# its tools/real_match.conf (sourced) sets:
#   REAL_MATCH_CLIPS=pistol,rifle     default clip list (weapon ids), or "play" for a game with none
#   REAL_MATCH_NAME="the real FC client"   subject wording        REAL_MATCH_REPOS=game-x,pack-y   judge --repos
#   REAL_MATCH_ASSET_PACK=fc-weapons       judge --asset-pack (optional)
#   REAL_MATCH_HUD=1                       the capture prints REALMATCH lines that must all be ok (default 0)
# Run as gamedev from the checkout or a ~/wt worktree:
#   tools/real_match.sh [--maps a,b] [--map-count 2] [--modes m,m] [--tiers default,low] [--weapons w,w] [--bots N] [--poi x,y,z|NAME[#N]]
#        [--local-packs DIR] [--no-capture] [--no-judge] [--review KEY]
# --local-packs DIR is copied to ./local_packs (gitignored, so the GPU box's sync carries it); the game's capture mounts each <id>/.
# Exit: 0 every capture clean and every verdict production ready, 1 otherwise.
set -uo pipefail
cd "$(dirname "$0")/../../.."
[[ -f tools/real_match.conf ]] && source tools/real_match.conf
out=screenshots/real_match
# Clips play at 4 fps (30 frames of ~0.3 s game time each = about 7 s of play), 1280x720 so the HUD text is legible after the judge's downscale.
cap=(--encode-fps 4 --size 1280x720) capture=1 judge=1 review= clips=${REAL_MATCH_CLIPS:-play}
name=${REAL_MATCH_NAME:-the game client}
while (($#)); do
  case $1 in
    --maps | --map-count | --modes | --tiers | --poi | --bots) cap+=("$1=$2"); shift 2 ;;
    --weapons | --clips) clips=$2; cap+=("--weapons=$2"); shift 2 ;;
    --local-packs)
      [[ -d $2 ]] || { echo "real_match.sh: --local-packs $2 is not a directory" >&2; exit 2; }
      rm -rf local_packs && mkdir local_packs && cp -a "$2"/. local_packs/ || exit 2
      cap+=("$1=local_packs"); shift 2 ;;
    --no-capture) capture=0; shift ;;
    --no-judge) judge=0; shift ;;
    --review) review=$2; shift 2 ;;
    *) echo "real_match.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
rc=0
if ((capture)); then
  bash addons/gs_game/tools/gs_game_visual_qa.sh --shot tools/real_match_shot.sh --out "$out" --fresh all --no-report -- "${cap[@]}" || rc=1
fi
log=$out/capture.log
if [[ ${REAL_MATCH_HUD:-0} == 1 ]]; then
  bad=$(grep -c '^REALMATCH .*"ok":false' "$log" 2> /dev/null || true)
  total=$(grep -c '^REALMATCH ' "$log" 2> /dev/null || true)
  echo "real_match.sh: HUD name against drawn model: ${total:-0} checked, ${bad:-0} mismatched"
  grep '^REALMATCH .*"ok":false' "$log" 2> /dev/null | cut -c1-300
  ((${bad:-0} == 0 && ${total:-0} > 0)) || rc=1
fi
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
    bash addons/gs_game/tools/gs_game_visual_judge.sh --clips "$out" --only "$item" --anims "$w" --out "$dir$w/judge" \
      --subject "$name playing $item ($w): first person (HUD as shipped), behind-right, an opponent standing in front looking back at the player" "${extra[@]}"
    j=$?
    verdict=wrong
    ((j == 0)) && verdict=good
    echo "real_match.sh: $item $w judge exit $j ($verdict)"
    ((j == 0)) || rc=1
    [[ -z $review ]] || ((j > 1)) || nightly review verdict "$review" "$w@$item" "$verdict" --note "judge exit $j, $dir$w/judge/verdict.json" || true
  done
done
exit "$rc"

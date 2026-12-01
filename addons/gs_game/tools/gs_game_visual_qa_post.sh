#!/usr/bin/env bash
# Posts a visual QA capture (gs_game_visual_qa.sh) to a nightly review item so the clips play in the viewer at their own
# rate: each <item>/<clip>.mp4 as a clip with its fps, frame count and verdict in --metrics (the viewer reads the file's
# own frame rate and steps one frame per 1/fps), and its first-person sheet as a filmstrip. Run from the game dir:
#   bash addons/gs_game/tools/gs_game_visual_qa_post.sh <review-key> [--out DIR] [--by NAME] [--variant before|after]
#        [--only item,item] [--clips clip,clip] [--fails] [--verdict FILE] [--lab]
# The real match is the default: in a game that ships tools/real_match.sh, without --out or --lab the tool posts
# screenshots/real_match (by real-match): each <item>/<weapon>.mp4 with its own <item>/<weapon>/judge/verdict.json, no
# report.md needed, and a verdict that names its asset (`asset`/`assets`, "pack/weapon_id") also goes to Nightly's asset
# score (nightly assets verdict). --lab (or --out) keeps the lab layout below.
# Every clip needs a fresh judge verdict (gs_game_visual_judge.sh, default FILE $out/judge/verdict.json): a clip is
# posted only when the judge says production_ready, or when each blocker/major defect has a filed nightly item
# (--give-up), or as --variant before. The post's look text is the verdict and its defects, and the item's review
# verdict is set to good only when every posted clip is production ready. The capture's metric PASS/FAIL is only a
# label: it never decides anything. --fails posts only the clips the judge did not pass; --variant pairs a fix's
# before and after.
# The review item must exist: nightly review new "<Game> visual QA" --key <game>-visual-qa-<date>.
set -euo pipefail
key=${1:?usage: gs_game_visual_qa_post.sh <review-key> [--out DIR] [--by NAME] [--variant before|after] [--only a,b] [--clips a,b] [--fails]}
shift
out= by= variant= only= clips= fails=0 verdict= lab=0
while (($#)); do
  case $1 in
    --out) out=$2; shift 2 ;;
    --by) by=$2; shift 2 ;;
    --variant) variant=$2; shift 2 ;;
    --only) only=,$2,; shift 2 ;;
    --clips | --anims) clips=,$2,; shift 2 ;;
    --fails) fails=1; shift ;;
    --verdict) verdict=$2; shift 2 ;;
    --lab) lab=1; shift ;;
    *) echo "gs_game_visual_qa_post.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
cd "$(dirname "$0")/../../.."
real=0
[[ -z $out && $lab == 0 && -f tools/real_match.sh ]] && real=1
out=${out:-screenshots/$([[ $real == 1 ]] && echo real_match || echo visual_qa)}
by=${by:-$([[ $real == 1 ]] && echo real-match || echo visual-qa)}
((real)) || [[ -f $out/report.md ]] || { echo "gs_game_visual_qa_post.sh: no $out/report.md in $PWD; run the capture first" >&2; exit 2; }
((real)) && [[ ! -d $out ]] && { echo "gs_game_visual_qa_post.sh: no $out in $PWD; run tools/real_match.sh first" >&2; exit 2; }
user_verdict=$verdict
verdict=${verdict:-$out/judge/verdict.json}
[[ -f $verdict || $real == 1 ]] || { echo "gs_game_visual_qa_post.sh: no judge verdict $verdict: run addons/gs_game/tools/gs_game_visual_judge.sh --clips $out first; a metric PASS is not a verdict" >&2; exit 3; }
gate=addons/gs_game/tools/gs_game_visual_verdict.py
declare -A item_good=() item_note=()
nightly=${NIGHTLY:-/home/core/stack/nightly/bin/nightly}
run_nightly() { if [[ $(id -un) == core || -n ${NIGHTLY:-} ]]; then "$nightly" "$@"; else sudo -u core "$nightly" "$@"; fi; }
# The nightly runs as core, which cannot read a gamedev worktree: hand it copies in a world-readable scratch dir.
stage=$(mktemp -d /tmp/visual-qa-post.XXXXXX)
trap 'rm -rf "$stage"' EXIT
chmod 755 "$stage"
report_fps=
[[ ! -f $out/report.md ]] || report_fps=$(sed -n 's/^fps: *\([0-9]*\).*/\1/p' "$out/report.md" | head -1)
posted=0 failed=0 refused=0
# report.md rows: | item | clip | verdict | why | ... |
while IFS='|' read -r _ item clip metric why _; do
  item=$(xargs <<< "$item"); clip=$(xargs <<< "$clip"); metric=$(xargs <<< "$metric")
  [[ $metric == PASS || $metric == FAIL ]] || continue
  [[ -z $only || $only == *",$item,"* ]] || continue
  [[ -z $clips || $clips == *",$clip,"* ]] || continue
  mp4=$out/$item/$clip.mp4 sheet=$out/$item/${clip}_fp_sheet.png
  [[ -f $mp4 ]] || { echo "gs_game_visual_qa_post.sh: no $mp4" >&2; failed=$((failed + 1)); continue; }
  vfile=$verdict
  # The real match judges one weapon per run: its verdict sits beside the clip.
  ((real)) && [[ -z $user_verdict ]] && vfile=$out/$item/$clip/judge/verdict.json
  [[ -f $vfile ]] || { echo "gs_game_visual_qa_post.sh: refusing $item $clip: no judge verdict $vfile (run tools/real_match.sh without --no-judge)" >&2; refused=$((refused + 1)); continue; }
  gate_args=("$vfile" "$item" "$clip" --mp4 "$mp4")
  [[ $variant == before ]] && gate_args+=(--before)
  if ! judged=$(env -u VISUAL_JUDGE_TRANSCRIPTS python3 "$gate" "${gate_args[@]}"); then
    echo "gs_game_visual_qa_post.sh: refusing $item $clip: $judged" >&2
    refused=$((refused + 1)); continue
  fi
  IFS=$'\t' read -r _ judge_says look <<< "$judged"
  ((fails == 0)) || [[ $judge_says == wrong ]] || continue
  frames=$(ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of csv=p=0 "$mp4" 2>/dev/null || echo 0)
  # The file's own rate (60/1), so a report written at another fps cannot mislabel it.
  fps=$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$mp4" 2>/dev/null | awk -F/ '$2 > 0 {printf "%g", $1 / $2}')
  fps=${fps:-${report_fps:-60}}
  why=$(xargs <<< "${why//\"/\'}" 2>/dev/null || true)
  metrics=$(printf '{"fps":"%s","frames":"%s","seconds":"%s","judge":"%s","metric_prefilter":"%s"}' "$fps" "$frames" "$(awk -v f="$frames" -v r="$fps" 'BEGIN{printf "%.2f", f/r}')" "$([[ $judge_says == good ]] && echo READY || echo NOT_READY)" "$metric")
  cp "$mp4" "$stage/${item}__$clip.mp4"; chmod 644 "$stage/${item}__$clip.mp4"
  args=(--label "$clip" --metrics "$metrics" --by "$by" --look "$look")
  [[ -z $variant ]] || args+=(--variant "$variant")
  run_nightly review media "$key" "$item" "$stage/${item}__$clip.mp4" --slot clip "${args[@]}" > /dev/null || { failed=$((failed + 1)); continue; }
  if [[ -f $sheet ]]; then
    cp "$sheet" "$stage/${item}__${clip}_sheet.png"; chmod 644 "$stage/${item}__${clip}_sheet.png"
    run_nightly review media "$key" "$item" "$stage/${item}__${clip}_sheet.png" --slot filmstrip "${args[@]}" > /dev/null || failed=$((failed + 1))
  fi
  posted=$((posted + 1))
  # Feed Nightly's asset score: a verdict.json that names its asset(s) is the verdict of those rows (lib/assets-verdict.mjs).
  mapfile -t assets < <(python3 -c 'import json,sys; j=json.load(open(sys.argv[1])); print("\n".join([r for r in [j.get("asset"), *(j.get("assets") or [])] if isinstance(r, str) and r]))' "$vfile" 2> /dev/null)
  for a in "${assets[@]}"; do
    [[ $variant != before ]] || break
    cp "$vfile" "$stage/${item}__${clip}_verdict.json"; chmod 644 "$stage/${item}__${clip}_verdict.json"
    run_nightly assets verdict "$a" --file "$stage/${item}__${clip}_verdict.json" > /dev/null || { echo "gs_game_visual_qa_post.sh: nightly assets verdict $a failed" >&2; failed=$((failed + 1)); }
  done
  [[ ${item_good[$item]:-good} == wrong ]] || item_good[$item]=$judge_says
  item_note[$item]="${item_note[$item]:-}$clip: ${look:0:600} "
done < <(if ((real)); then for f in "$out"/*/*.mp4; do [[ -f $f ]] && printf '| %s | %s | PASS | |\n' "$(basename "$(dirname "$f")")" "$(basename "$f" .mp4)"; done; else cat "$out/report.md"; fi)
# The item's review verdict is the judge's, never the author's: good only when every posted clip is production ready.
if [[ $variant != before ]]; then
  for item in "${!item_good[@]}"; do
    run_nightly review verdict "$key" "$item" "${item_good[$item]}" --note "${item_note[$item]:0:1500}" > /dev/null || failed=$((failed + 1))
  done
fi
echo "gs_game_visual_qa_post.sh: posted $posted clips to review $key${variant:+ ($variant)}, $failed failed, $refused refused without a passing or filed verdict"
((failed == 0 && refused == 0))

#!/usr/bin/env bash
# The on-box half of a visual QA capture (docs/visual-qa.md): runs the game's capture script under xvfb at a fixed fps,
# turns each clip's frames into labelled contact sheets (PNG, which gpu.sh brings back) and one clip of the three views
# side by side at the same fps into --clip-dir, then drops the frames. A game's tools/<name>_shot.sh execs this (gpu.sh
# only runs a game's tools/*.sh):
#   exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_visual_qa_shot.sh" --script tools/visual_qa.gd -- "$@"
# Own options (before --):
#   --script PATH    the capture script (a GSGameVisualQaCapture, or any script writing the same frames); required
#   --out DIR        default screenshots/visual_qa      --clip-dir DIR   where the mp4s go (default: --out)
#   --encode-fps N   playback fps of sheets and clips, default = --fps (a game-time-per-frame capture wants it far lower: 12 frames at 60 are 0.2 s)
#   --fps N          default 60                         --size WxH    window and first-person view, default 960x540
#   --sheet-rate N   sheet cells per second of clip, default 15; --cell PX cell width, default 240; --cols N, default 8
#   --keep REGEX     more log lines to keep besides VISUALQA lines and errors      --timeout S  default 3300 (0 = none)
# Exit 77: the project's import could not be completed (gs_game_import_ready.py), and nothing was rendered.
# Everything after -- goes to the capture script; --out, --fps and --clip-dir there override the ones above (--clips there
# is the capture's clip-name filter).
# Frames: <out>/<item>/_frames/<clip>/{f,t,o}_NNN.jpg (a fp_<clip> folder name also works). Output per clip:
# <out>/<item>/<clip>_{fp,tp,op}_sheet.png and <clips>/<item>__<clip>.mp4. A first-person burst (docs/real-match.md#the-first-person-burst)
# in <clip>/burst_<P>/b_NNN.jpg with its burst.json ({"fps": N}) becomes <out>/<item>/<clip>_burst<P>_sheet.png: every frame, labelled with
# its index and the seconds since the press, --burst-cell PX wide (default 320), --burst-cols (default 6) to a row.
set -euo pipefail
cd "$(dirname "$0")/../../.."
script= out=screenshots/visual_qa clips= fps=60 enc= size=960x540 rate=15 cell=240 cols=8 keep= limit=3300 bcell=320 bcols=6
while (($#)); do
  case $1 in
    --script) script=$2; shift 2 ;;
    --out) out=$2; shift 2 ;;
    --clip-dir) clips=$2; shift 2 ;;
    --fps) fps=$2; shift 2 ;;
    --size) size=$2; shift 2 ;;
    --encode-fps) enc=$2; shift 2 ;;
    --sheet-rate) rate=$2; shift 2 ;;
    --cell) cell=$2; shift 2 ;;
    --cols) cols=$2; shift 2 ;;
    --burst-cell) bcell=$2; shift 2 ;;
    --burst-cols) bcols=$2; shift 2 ;;
    --keep) keep=$2; shift 2 ;;
    --timeout) limit=$2; shift 2 ;;
    --) shift; break ;;
    *) echo "gs_game_visual_qa_shot.sh: unknown option $1 (capture script arguments go after --)" >&2; exit 2 ;;
  esac
done
pass=("$@")
# --out, --fps and --clip-dir go on as --flag=value: a bare folder after a flag would be taken by a game's drop intake for a map.
rest=()
for ((i = 0; i < ${#pass[@]}; i++)); do
  case ${pass[i]} in
    --out) out=${pass[i+1]}; i=$((i + 1)) ;;
    --fps) fps=${pass[i+1]}; i=$((i + 1)) ;;
    --clip-dir) clips=${pass[i+1]}; i=$((i + 1)) ;;
    --encode-fps) enc=${pass[i+1]}; i=$((i + 1)) ;;
    --size) size=${pass[i+1]}; i=$((i + 1)) ;;
    *) rest+=("${pass[i]}") ;;
  esac
done
[[ -n $script && -f $script ]] || { echo "gs_game_visual_qa_shot.sh: --script names no file: '$script'" >&2; exit 2; }
enc=${enc:-$fps}
for v in fps enc rate cell cols limit bcell bcols; do
  [[ ${!v} =~ ^[0-9]+$ ]] || { echo "gs_game_visual_qa_shot.sh: --$v must be a whole number, not ${!v}" >&2; exit 2; }
done
((fps >= 1 && rate >= 1 && cell >= 16 && cols >= 1)) || { echo "gs_game_visual_qa_shot.sh: --fps, --sheet-rate and --cols must be at least 1, --cell at least 16" >&2; exit 2; }
[[ $size =~ ^([0-9]+)x([0-9]+)$ ]] || { echo "gs_game_visual_qa_shot.sh: --size is WxH, not $size" >&2; exit 2; }
height=${BASH_REMATCH[2]}
clips=${clips:-$out}
mkdir -p "$out" "$clips"
rc=0
run=(timeout "$limit")
((limit > 0)) || run=()
# A fresh checkout or ~/wt worktree has no .godot/ yet, so --script cannot resolve the addons' class_names
# ("Could not resolve class"): import once first.
# A box keeps its copy of the project between jobs, so its cache can also be stale: a class_name added since (GSGameRealMatch,
# 2026-12-01) is then missing from it. Import again when any addon script is newer than the cache, or declares a class_name the
# cache does not list (an upload keeps source mtimes, so a stale cache can be newer than a script that is new to it).
cache=.godot/global_script_class_cache.cfg
stale=
if [[ -f $cache ]]; then
  while read -r cn; do
    grep -q "\"class\": &\"$cn\"\|\"class\": \"$cn\"" "$cache" || { stale=$cn; break; }
  done < <(grep -RhoE --include='*.gd' '^class_name [A-Za-z0-9_]+' -- addons 2> /dev/null | awk '{print $2}' | sort -u)
fi
force=()
if [[ ! -f $cache ]] || [[ -n $stale ]] || [[ -n $(find -L addons -name '*.gd' -newer "$cache" -print -quit 2> /dev/null) ]]; then
  force=(--force)
fi
# The cache exists long before an import is finished, so an import cut short passes the test above and films a match with no
# weapon models: every output must exist, or nothing is rendered (exit 77).
irc=0
python3 -I addons/gs_game/tools/gs_game_import_ready.py --godot "${GODOT:-godot}" --timeout "$limit" "${force[@]}" || irc=$?
if ((irc != 0)); then
  echo "gs_game_visual_qa_shot.sh: ERROR: nothing was captured, the project's import is not complete (above)" >&2
  exit "$irc"
fi
# --keep is matched as ERE, but the games' real_match_shot.sh write grep's basic \| for "or": read it as the alternation they mean.
keep=${keep//\\|/|}
xvfb-run -a -s "-screen 0 ${size}x24" "${run[@]}" "${GODOT:-godot}" --path . --resolution "$size" --fixed-fps "$fps" \
  --script "$script" -- --out="$out" --fps="$fps" "${rest[@]}" 2>&1 \
  | grep -E "^VISUALQA|^REALMATCH_ROUTE |^REALMATCH_ARMS |^REALMATCH_BURST |SCRIPT ERROR|ERROR: .*visual_qa|^visual_qa: ${keep:+|$keep}" || rc=$?
# A sheet cell every fps/rate frames (every frame when fps <= rate), cols to a row, each labelled with frame index and time.
every=$((enc / rate))
((every >= 1)) || every=1
sheet() {
  local pattern=$1 count=$2 dest=$3
  local rows=$(((count / every + cols) / cols))
  ffmpeg -y -loglevel error -framerate "$enc" -i "$pattern" -vf \
    "scale=$cell:-2,drawtext=text='#%{n} %{pts\:flt}s':x=4:y=4:fontsize=14:fontcolor=white:box=1:boxcolor=black@0.6,select='not(mod(n\,$every))',tile=${cols}x${rows}:padding=2" \
    -frames:v 1 "$dest" || echo "VISUALQA_SHEET failed: $dest"
}
# The views side by side at the window's height, every frame.
clip() {
  local d=$1 dest=$2 in=(-framerate "$enc" -i "$1/f_%03d.jpg") filter="[0:v]null,"
  if [[ -e $d/t_000.jpg && -e $d/o_000.jpg ]]; then
    in+=(-framerate "$enc" -i "$d/t_%03d.jpg" -framerate "$enc" -i "$d/o_%03d.jpg")
    filter="[0:v]scale=-2:$height[f];[1:v]scale=-2:$height[t];[2:v]scale=-2:$height[o];[f][t][o]hstack=inputs=3,"
  fi
  ffmpeg -y -loglevel error "${in[@]}" -filter_complex \
    "${filter}null" \
    -c:v libx264 -preset veryfast -crf 22 -pix_fmt yuv420p -r "$enc" "$dest" || echo "VISUALQA_CLIP failed: $dest"
}
for d in "$out"/*/_frames/*/; do
  [[ -d $d ]] || continue
  d=${d%/}
  name=$(basename "$d"); name=${name#fp_}; item=$(dirname "$(dirname "$d")")
  n=$(find "$d" -name 'f_*.jpg' | wc -l)
  ((n > 0)) || continue
  sheet "$d/f_%03d.jpg" "$n" "$item/${name}_fp_sheet.png"
  [[ -e $d/t_000.jpg ]] && sheet "$d/t_%03d.jpg" "$n" "$item/${name}_tp_sheet.png"
  [[ -e $d/o_000.jpg ]] && sheet "$d/o_%03d.jpg" "$n" "$item/${name}_op_sheet.png"
  clip "$d" "$clips/$(basename "$item")__${name}.mp4"
  # Each first-person burst: one sheet of every frame at the burst's own fps, so the label is the game time since the press.
  for b in "$d"/burst_*/; do
    [[ -e ${b}b_000.jpg ]] || continue
    b=${b%/}
    bn=$(find "$b" -name 'b_*.jpg' | wc -l)
    bfps=$(sed -n 's/.*"fps":\([0-9]*\).*/\1/p' "$b/burst.json" 2> /dev/null)
    bfps=${bfps:-60}
    brows=$(((bn + bcols - 1) / bcols))
    ffmpeg -y -loglevel error -framerate "$bfps" -start_number 0 -i "$b/b_%03d.jpg" -vf \
      "scale=$bcell:-2,drawtext=text='$name +%{eif\:(n+1)*1000/$bfps\:d} ms  #%{n}':x=4:y=4:fontsize=16:fontcolor=white:box=1:boxcolor=black@0.6,tile=${bcols}x${brows}:padding=2" \
      -frames:v 1 "$item/${name}_burst${b##*burst_}_sheet.png" || echo "VISUALQA_SHEET failed: $item/${name}_burst${b##*burst_}_sheet.png"
  done
done
rm -rf "$out"/*/_frames
# the judge reads these as another user: sheets and clips must be world-readable
chmod -R a+rX "$out" "$clips" 2> /dev/null || true
echo "gs_game_visual_qa_shot.sh: $(find "$out" -name '*_sheet.png' | wc -l) sheets in $out, $(find "$clips" -name '*.mp4' | wc -l) clips at $enc fps in $clips"
exit $rc

#!/usr/bin/env bash
# The on-box half of a view model capture (docs/viewmodel-capture.md): runs the game's capture script with Godot's movie
# writer (picture and audio in step, fixed fps), then cuts each "VMCLIP <item> <clip> <first frame> <frames>" line it printed
# into <clip-dir>/<item>__<clip>.mp4 with its sound. Options (before --): --script PATH (required), --shards N (one movie
# per shard of the script's --shard k/N, so an AVI stays under its 4 GB limit), --out, --clip-dir, --fps (30), --size
# (1280x720), --timeout S per shard. Everything after -- goes to the script. Prints one VMCAPTURE {json} line per clip.
set -euo pipefail
cd "$(dirname "$0")/../../.."
script= out=screenshots/viewmodel clips= fps=30 size=1280x720 shards=1 limit=900
while (($#)); do
  case $1 in
    --script) script=$2; shift 2 ;;
    --shards) shards=$2; shift 2 ;;
    --out) out=$2; shift 2 ;;
    --clip-dir) clips=$2; shift 2 ;;
    --fps) fps=$2; shift 2 ;;
    --size) size=$2; shift 2 ;;
    --timeout) limit=$2; shift 2 ;;
    --) shift; break ;;
    *) echo "gs_game_viewmodel_shot.sh: unknown option $1 (capture script arguments go after --)" >&2; exit 2 ;;
  esac
done
rest=()
while (($#)); do
  case $1 in
    --out) out=$2; shift 2 ;;
    --clip-dir) clips=$2; shift 2 ;;
    --fps) fps=$2; shift 2 ;;
    *) rest+=("$1"); shift ;;
  esac
done
[[ -n $script && -f $script ]] || { echo "gs_game_viewmodel_shot.sh: --script names no file: '$script'" >&2; exit 2; }
[[ $fps =~ ^[1-9][0-9]*$ && $shards =~ ^[1-9][0-9]*$ && $limit =~ ^[1-9][0-9]*$ ]] || { echo "gs_game_viewmodel_shot.sh: --fps, --shards and --timeout are whole numbers of at least 1" >&2; exit 2; }
clips=${clips:-$out}
mkdir -p "$out" "$clips"
python3 -I addons/gs_game/tools/gs_game_import_ready.py --godot "${GODOT:-godot}" --timeout "$limit" --force
total=0
for ((k = 0; k < shards; k++)); do
  movie=$PWD/$out/_movie_$k.avi log=$out/vm_$k.log
  rc=0
  xvfb-run -a -s "-screen 0 ${size}x24" timeout "$limit" "${GODOT:-godot}" --path . --resolution "$size" --fixed-fps "$fps" \
    --write-movie "$movie" --script "$script" -- --out="$out" --fps="$fps" --shard "$k/$shards" "${rest[@]}" > "$log" 2>&1 || rc=$?
  grep -E '^(VMSKIP|WEAPON_LAB)|SCRIPT ERROR|Using Device|Vulkan|OpenGL API' "$log" | grep -vE 'done$' | head -60 || true
  grep '^VMMODEL ' "$log" || true
  echo "VMSHARD $k/$shards exit $rc"
  while read -r _ item clip first count; do
    dest=$clips/${item}__${clip}.mp4
    # Movie Maker frames are full-range JPEG: convert to limited range (docs/visual-qa-root-cause.md).
    ffmpeg -nostdin -y -loglevel error -ss "$(awk -v a="$first" -v f="$fps" 'BEGIN{printf "%.4f", a/f}')" -i "$movie" \
      -t "$(awk -v a="$count" -v f="$fps" 'BEGIN{printf "%.4f", a/f}')" -vf scale=in_range=pc:out_range=tv \
      -c:v libx264 -preset veryfast -crf 23 -pix_fmt yuv420p -color_range tv -c:a aac -b:a 128k -movflags +faststart "$dest" \
      || { echo "VMFAIL $item $clip cut failed"; continue; }
    peak=$(ffmpeg -nostdin -i "$dest" -vn -af volumedetect -f null - 2>&1 | sed -n 's/.*max_volume: \(.*\) dB/\1/p')
    echo "VMCAPTURE {\"item\":\"$item\",\"clip\":\"$clip\",\"frames\":$count,\"fps\":$fps,\"peak_db\":${peak:--91}}"
    total=$((total + 1))
  done < <(grep '^VMCLIP ' "$log")
  rm -f "$movie"
done
chmod -R a+rX "$out" "$clips" 2> /dev/null || true
echo "gs_game_viewmodel_shot.sh: $total clips at $fps fps in $clips"
((total > 0))

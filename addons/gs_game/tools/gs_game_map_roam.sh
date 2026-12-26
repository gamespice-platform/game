#!/usr/bin/env bash
# Map roam every game shares (docs/map-roam.md): a GPU box walks each map's nav mesh, captures frames and sweeps materials and props, then the
# fresh judge reads the contact sheet and writes screenshots/map_roam/<map>/judge/verdict.json with the asset it is about. Every capture
# writes its own screenshots/map_roam/_runs/<run>/ and only then points screenshots/map_roam/<map> (a link) at it, so no roam ever deletes
# or overwrites another's videos, run beside it or after it. A game's
# tools/map_roam.sh is `exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_map_roam.sh" "$@"`; its tools/map_roam.conf (sourced) sets
#   MAP_ROAM_NAME="the FC maps"  MAP_ROAM_REPOS=game-x   MAP_ROAM_ASSET_PACK=fc-dm-maps   (asset = pack/map)
#   MAP_ROAM_ASSET_PACKS="surf_*=fc-surf-dm-maps"   (glob=pack ..., for maps that ship in another pack; --asset-pack overrides both)
# Run as gamedev from the checkout or a ~/wt worktree (staging01/02 through gpu.sh, never Chrome here):
#   tools/map_roam.sh [--maps a,b] [--map-count 2] [--local-packs DIR] [--step 4] [--spin 8] [--max-frames 150] [--eye 1.7]
#        [--no-capture] [--no-judge] [--asset-pack P] [--orig-packs DIR] [--publish [KEY]] [--require-gpu]
#        [--min-coverage 80] [--min-reached 25]
# MAP_ROAM_KEEP_DAYS (default 7, 0 = keep all): older runs no <map> link points at are removed.
# --orig-packs DIR stages the unconverted `<id>_orig` pack folders (gs-map-convert `regen --orig-textures`) the game's `_load_original` builds for the roam of the original.
# `<id>_orig` folders are references: swept and published, never judged and never counted in the exit code.
# --publish puts every roam under screenshots/map_roam (the converted map and its `<id>_orig` original, same camera coordinates) on the Nightly
# review item KEY (default map-roams) through gs-map-convert/tools/roam_publish.py ($ROAM_PUBLISH, else ../gs-map-convert, else the gamedev checkout).
# --require-gpu never renders on this machine when no GPU box takes the capture (gs_game_visual_qa.sh waits GPU_SHOT_WAIT x GPU_TRIES): exit 76, nothing published.
# --min-coverage P: a map whose roam saw less than P % of its walkable samples fails the run (0 = no floor): its flags and its verdict speak
# for the seen part only. The printed `unseen` line says why the rest was missed.
# --min-reached P: the walkable samples are the floor a way from a spawn leads to; when that is less than P % of all floor on the nav mesh and
# one island left out is bigger than all of it, the roam saw a corner of the map (a door baked shut, a missing ladder) and its coverage says nothing: the run
# fails (0 = off; surf_* maps only print it, nobody walks their ramps).
# Exit: 0 clean sweep, enough coverage and production-ready verdicts, 1 sweep flags, low coverage or a judge defect, 2 usage, 76 no GPU box (--require-gpu).
set -uo pipefail
cd "$(dirname "$0")/../../.."
[[ -f tools/map_roam.conf ]] && source tools/map_roam.conf
base=screenshots/map_roam
out=$base
run_id=$(date +%Y%m%d-%H%M%S)-$$
keep_days=${MAP_ROAM_KEEP_DAYS:-7}
min_cov=${MAP_ROAM_MIN_COVERAGE:-80}
min_reach=${MAP_ROAM_MIN_REACHED:-25}
cap=() local_src= orig_src= vqa=() capture=1 judge=1 pack=${MAP_ROAM_ASSET_PACK:-} maps= publish=0 pub_key=map-roams pack_rules=${MAP_ROAM_ASSET_PACKS:-}
while (($#)); do
  case $1 in
    --maps | --map) maps=$2; cap+=(--maps "$2"); shift 2 ;;
    --step | --spin | --max-frames | --eye | --map-count) cap+=("$1" "$2"); shift 2 ;;
    --local-packs)
      [[ -d $2 ]] || { echo "map_roam.sh: --local-packs $2 is not a directory" >&2; exit 2; }
      local_src=$2; shift 2 ;;
    --orig-packs)
      [[ -d $2 ]] || { echo "map_roam.sh: --orig-packs $2 is not a directory" >&2; exit 2; }
      orig_src=$2; shift 2 ;;
    --min-coverage)
      [[ ${2:-} =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "map_roam.sh: --min-coverage takes a percentage" >&2; exit 2; }
      min_cov=$2; shift 2 ;;
    --min-reached)
      [[ ${2:-} =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "map_roam.sh: --min-reached takes a percentage" >&2; exit 2; }
      min_reach=$2; shift 2 ;;
    --asset-pack) pack=$2 pack_rules=; shift 2 ;;
    --publish)
      publish=1; shift
      if [[ ${1:-} && $1 != --* ]]; then pub_key=$1; shift; fi ;;
    --no-capture) capture=0; shift ;;
    --no-judge) judge=0; shift ;;
    --require-gpu) vqa+=(--require-gpu); shift ;;
    *) echo "map_roam.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
# Points $base/<name> at this run's copy of it. A real folder or file there (a run from before per-run folders) moves under _runs first.
link_run() {
  local name=$1 to=$base/$1
  if [[ -e $to && ! -L $to ]]; then
    mkdir -p "$base/_runs/before-$run_id" && mv "$to" "$base/_runs/before-$run_id/$name" || return 1
  fi
  ln -sfn "_runs/$run_id/$name" "$base/.$name.$run_id" && mv -Tf "$base/.$name.$run_id" "$to"
}
# Removes runs older than keep_days that no link in $base points into.
prune_runs() {
  ((keep_days > 0)) || return 0
  local run link live
  for run in "$base"/_runs/*/; do
    run=$(basename "$run")
    [[ -n $(find "$base/_runs/$run" -maxdepth 0 -mmin +$((keep_days * 1440))) ]] || continue
    live=0
    for link in "$base"/*; do
      [[ -L $link && $(readlink "$link") == "_runs/$run/"* ]] && { live=1; break; }
    done
    ((live)) || rm -rf "${base:?}/_runs/${run:?}"
  done
}
rc=0
if ((capture)); then
  out=$base/_runs/$run_id
  mkdir -p "$out" || exit 2
  # each run mounts its own copy of the packs: a second roam of this checkout must not swap them under the first
  staged=()
  trap '((${#staged[@]})) && rm -rf "${staged[@]}"' EXIT
  for pair in "local_packs:$local_src" "orig_packs:$orig_src"; do
    kind=${pair%%:*} src=${pair#*:}
    [[ -n $src ]] || continue
    mkdir -p "$kind/$run_id" && staged+=("$kind/$run_id") && cp -a "$src"/. "$kind/$run_id/" || exit 2
    cap+=("--${kind/_/-}" "$kind/$run_id")
  done
  bash addons/gs_game/tools/gs_game_visual_qa.sh --shot tools/map_roam_shot.sh --out "$out" --fresh all --no-report "${vqa[@]}" -- "${cap[@]}"
  case $? in 0) ;; 76) exit 76 ;; *) rc=1 ;; esac
fi
# gpu.sh copies back images and video only; the script also prints each report on a ROAMREPORT line
if [[ -f $out/capture.log ]]; then
  python3 - "$out" << 'PY'
import json, os, sys
out = sys.argv[1]
for line in open(os.path.join(out, "capture.log"), errors="replace"):
    if line.startswith("ROAMREPORT "):
        r = json.loads(line[11:])
        d = os.path.join(out, r["map"])
        os.makedirs(d, exist_ok=True)
        json.dump(r, open(os.path.join(d, "report.json"), "w"), indent=2)
PY
fi
if ((capture)); then
  # a map this run has no report for keeps pointing at its last good run
  for dir in "$out"/*/; do
    [[ -f $dir/report.json ]] || continue
    link_run "$(basename "$dir")" || rc=1
  done
  [[ -f $out/capture.log ]] && { link_run capture.log || rc=1; }
  prune_runs
  echo "map_roam.sh: this run's output is $out"
fi
for dir in "$out"/*/; do
  item=$(basename "$dir")
  [[ -f $dir/report.json ]] || continue
  # `<id>_orig` is the unconverted original, a reference for the judge, not an asset: its sweep is printed but never fails the run
  orig_ok=1
  [[ $item == *_orig ]] && orig_ok=0
  python3 - "$dir/report.json" "$item" "$orig_ok" "$min_cov" "$min_reach" << 'PY' || { ((orig_ok)) && rc=1; }
import json, sys
r = json.load(open(sys.argv[1]))
print("map_roam.sh: %s coverage %.1f%% (%d/%d samples), %d frames, flags %s" % (sys.argv[2], r["coverage_pct"], r["seen_samples"], r["walkable_samples"], r["frames"], r["flag_counts"] or "none"))
for f in r["flags"]:
    print("  %-26s x%-3d %s | %s" % (f["kind"], f["count"], f["detail"], f["first"].get("texture") or f["first"].get("colour") or f["first"]["node"]))
u = r.get("unseen") or {}
if u:
    print("  unseen: " + ", ".join("%s %s" % (k, v) for k, v in u.items() if not isinstance(v, (dict, list))))
low = sys.argv[3] == "1" and r["coverage_pct"] < float(sys.argv[4])
if low:
    print("map_roam.sh: %s LOW COVERAGE: %.1f%% is under the %s%% floor (docs/map-roam.md, Coverage)" % (sys.argv[2], r["coverage_pct"], sys.argv[4]))
reached = r.get("reached_pct")
hollow = False
if reached is not None:
    print("  reached: %.1f%% of %d floor samples, %d spawn group(s); left out: %s" % (reached, r["floor_samples"], r["spawn_groups"],
          ", ".join("%d at %s" % (c["samples"], c["at"]) for c in r["cut_off"]) or "nothing"))
    hollow = (sys.argv[3] == "1" and not sys.argv[2].startswith("surf_") and reached < float(sys.argv[5])
              and max((c["samples"] for c in r["cut_off"]), default=0) > r["walkable_samples"])
if hollow:
    print("map_roam.sh: %s HOLLOW ROAM: a way from a spawn leads to %.1f%% of its floor, under %s%% (docs/map-roam.md, Hollow roam)" % (sys.argv[2], reached, sys.argv[5]))
sys.exit(1 if low or hollow or (r["flags"] and sys.argv[3] == "1") else 0)
PY
done
publish_roams() {
  ((publish)) || return 0
  local tool
  for tool in "${ROAM_PUBLISH:-}" "$PWD/../gs-map-convert/tools/roam_publish.py" /home/gamedev/godot/gs-map-convert/tools/roam_publish.py; do
    [[ -n $tool && -f $tool ]] && break
    tool=
  done
  [[ -n $tool ]] || { echo "map_roam.sh: --publish: roam_publish.py (gs-map-convert) not found; set ROAM_PUBLISH" >&2; return 1; }
  python3 "$tool" "$out" --key "$pub_key" ${maps:+--maps "$maps"}
}
if ! ((judge)); then
  publish_roams || rc=1
  exit "$rc"
fi
# the pack a map ships in: the first MAP_ROAM_ASSET_PACKS glob that matches its id, else MAP_ROAM_ASSET_PACK
pack_of() {
  local rule
  local -a rules
  read -ra rules <<< "$pack_rules"
  for rule in "${rules[@]}"; do
    # shellcheck disable=SC2053  # the left side of the rule is a glob
    [[ $1 == ${rule%%=*} ]] && { echo "${rule#*=}"; return; }
  done
  echo "$pack"
}
for dir in "$out"/*/; do
  item=$(basename "$dir")
  mp4=$dir/roam.mp4
  [[ -f $mp4 ]] || continue
  [[ $item == *_orig ]] && { echo "map_roam.sh: $item is the original (reference), not judged as an asset"; continue; }
  item_pack=$(pack_of "$item")
  repos=${MAP_ROAM_REPOS:-}${item_pack:+${MAP_ROAM_REPOS:+,}$item_pack}
  bash addons/gs_game/tools/gs_game_visual_judge.sh --clips "$out" --no-arms --only "$item" --anims roam --out "${dir}judge" \
    --subject "a roam of the whole map $item of ${MAP_ROAM_NAME:-the game} at eye height: the spawns looked around from, a view of every room and open areas; judge walls, floors, props and vehicles for missing, wrong, stretched or flat-coloured materials" --repos "$repos"
  j=$?
  [[ -f ${dir}judge/verdict.json ]] && python3 - "${dir}judge/verdict.json" "${item_pack:+$item_pack/}$item" "${dir}report.json" << 'PY'
import json, sys, datetime
p = sys.argv[1]
j = json.load(open(p))
j["asset"] = sys.argv[2]
j["at"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
j["roam"] = json.load(open(sys.argv[3]))
json.dump(j, open(p, "w"), indent=2)
PY
  echo "map_roam.sh: $item judge exit $j"
  ((j == 0)) || rc=1
done
publish_roams || rc=1
exit "$rc"

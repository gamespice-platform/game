#!/usr/bin/env bash
# Roams of one checkout must never delete each other's videos (surf_crzyfrog_reloaded, 2026-12-25).
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tools=$tmp/addons/gs_game/tools
mkdir -p "$tools" "$tmp/packs/p"
cp "$repo/addons/gs_game/tools/gs_game_map_roam.sh" "$tools/"
# stands in for the GPU capture: it wipes its --out like the real one's --fresh all, then films each --maps entry
cat > "$tools/gs_game_visual_qa.sh" <<'STUB'
out= maps= packs=
while (($#)); do
  case $1 in --out) out=$2; shift ;; --maps) maps=$2; shift ;; --local-packs) packs=$2; shift ;; esac
  shift
done
rm -f "$out"/*/*.mp4
sleep "${STUB_SLEEP:-0}"
[[ -z $packs || -d $packs/p ]] || exit 1
: > "$out/capture.log"
IFS=, read -ra list <<< "$maps"
for m in "${list[@]}"; do
  mkdir -p "$out/$m" && echo "${STUB_TAG:-x}" > "$out/$m/roam.mp4"
  echo "ROAMREPORT {\"map\":\"$m\",\"coverage_pct\":99,\"seen_samples\":1,\"walkable_samples\":1,\"frames\":1,\"flag_counts\":{},\"flags\":[]}" >> "$out/capture.log"
done
STUB
base=$tmp/screenshots/map_roam
roam() { timeout 60 bash "$tools/gs_game_map_roam.sh" --no-judge --local-packs "$tmp/packs" --maps "$@" > /dev/null; }
fail() { echo "FAIL: $*" >&2; exit 1; }
videos() { find "$base/_runs" -path "*/$1/roam.mp4" | wc -l; }
# a folder left by a roam from before per-run output
mkdir -p "$base/old" && echo legacy > "$base/old/roam.mp4"
roam a,old
STUB_TAG=second roam b
[[ -f $base/a/roam.mp4 ]] || fail "a later roam of another map deleted a's video"
STUB_SLEEP=2 roam c &
first=$!
STUB_SLEEP=1 roam d &
second=$!
wait "$first" || fail "parallel roam c failed"
wait "$second" || fail "parallel roam d failed"
for m in a b c d old; do [[ -f $base/$m/roam.mp4 ]] || fail "$m has no video"; done
STUB_TAG=again roam a
[[ $(cat "$base/a/roam.mp4") == again ]] || fail "a does not point at its newest run"
[[ $(videos a) == 2 ]] || fail "the earlier run of a was lost"
[[ $(videos old) == 2 ]] || fail "the legacy folder was lost"
[[ -z $(ls -A "$tmp/local_packs") ]] || fail "staged packs left behind"
echo "PASS test_map_roam_runs"

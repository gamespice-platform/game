#!/usr/bin/env bash
# Renders a game's standard shots and compares them to tests/golden/<case>_<shot>.png. The shared script (gs-game/tools);
# a game's tools/visual_check.sh cds to its root and execs it, and tools/qa.conf sets VISUAL_CASES (default cases),
# VISUAL_SHOTS (names, default "overview eye roof") and visual_render CASE (writes screenshots/<case>_<shot>.png).
#
#   tools/visual_check.sh                 every default case
#   tools/visual_check.sh dm_box          one case
#   tools/visual_check.sh --update [CASE] re-record the goldens (look at them first)
#   tools/visual_check.sh --post          also send the result to the nightly panel's /qa (kind visual) through dev01
#
# Frames are 800x450 (RESOLUTION) to keep the goldens small. Tolerances for GPU noise:
# VISUAL_PIXEL_TOL, VISUAL_MAX_PCT, VISUAL_MAX_MEAN (see visual_compare.py). A failing frame
# leaves golden | frame | diff in .godot/test-logs/visual/.
#
# Renderer pinning: goldens only mean something against frames from the same renderer, so the check renders with
# RENDERER=${VISUAL_RENDERER:-gl_compatibility} (what the client shell draws) and, unless GPU_OFFLOAD is set, locally
# (GPU_OFFLOAD=0: the software renderer is the same on every box, a GPU box is not). The renderer found in the render log
# ("<method>|<device>", e.g. Compatibility|Mesa - llvmpipe) is recorded in tests/golden/renderer.txt by --update; a check
# on another renderer stops with exit 3 and says so instead of reporting every frame as a finding. No record yet: it warns
# and compares anyway. The heavy-queue wait is capped by VISUAL_QUEUE_WAIT seconds (default 1800, 0 = unlimited); past it
# the run is skipped (exit 75, "visual: SKIPPED"), never a failure and never a pass.
set -uo pipefail
SHARED=$(cd "$(dirname "$0")" && pwd)
ROOT=$PWD
GAME=$(basename "$ROOT")
[ -f tools/qa.conf ] || { echo "visual: no tools/qa.conf in $ROOT" >&2; exit 2; }
# shellcheck disable=SC1091
. tools/qa.conf
shots=(${VISUAL_SHOTS:-overview eye roof})

update=0
post=0
maps=()
for arg in "$@"; do
    case "$arg" in
        --update) update=1 ;;
        --post) post=1 ;;
        *) maps+=("$arg") ;;
    esac
done
[ ${#maps[@]} -eq 0 ] && maps=(${VISUAL_CASES:?tools/qa.conf must set VISUAL_CASES})

out=.godot/test-logs/visual
mkdir -p "$out" tests/golden
export RESOLUTION="${RESOLUTION:-800x450}"
export RENDERER="${VISUAL_RENDERER:-gl_compatibility}"
export GPU_OFFLOAD="${GPU_OFFLOAD:-0}"
export HEAVY_MAX_WAIT="${HEAVY_MAX_WAIT:-${VISUAL_QUEUE_WAIT:-1800}}"
record=tests/golden/renderer.txt
renderer_of() { # the render log's method and device, without driver versions: "Compatibility|Mesa - llvmpipe"
    grep -m1 -oE '(Forward\+|Mobile|Compatibility) - Using Device: .*' "$1" | sed -E 's/ - Using Device: /|/; s/ *\(.*$//'
}
seen=""
failed=0
failed_maps=()
total=0
fails=$out/fails.txt; : >"$fails"   # every FAIL line of this run: the posted summary.log carries them as the reasons
fail() { echo "FAIL $*" | tee -a "$fails"; }

for map in "${maps[@]}"; do
    for shot in "${shots[@]}"; do rm -f "screenshots/${map}_${shot}.png"; done
    visual_render "$map" >"$out/$map.log" 2>&1; rc=$?
    if [ $rc -ne 0 ] && grep -q "^heavy: gave up after" "$out/$map.log"; then
        echo "visual: SKIPPED $map: waited more than ${HEAVY_MAX_WAIT}s in the heavy queue (infrastructure, not a finding)"
        exit 75
    fi
    if [ $rc -ne 0 ]; then
        fail "$map: render failed, see $out/$map.log"
        failed=$((failed + 1)); failed_maps+=("$map")
        continue
    fi
    got=$(renderer_of "$out/$map.log")
    if [ -z "$seen" ] && [ -n "$got" ]; then
        seen=$got
        if [ $update -eq 1 ]; then
            echo "$seen" >"$record"
        elif [ -s "$record" ] && [ "$(head -1 "$record")" != "$seen" ]; then
            echo "visual: RENDERER MISMATCH: goldens were recorded on '$(head -1 "$record")', this run drew on '$seen'. Not compared (every frame would differ). Run on the recorded renderer, or re-record with tools/visual_check.sh --update (look at the frames first)." >&2
            exit 3
        elif [ ! -s "$record" ]; then
            echo "visual: warning: $record missing, goldens have no recorded renderer (this run: $seen); --update records it" >&2
        fi
    fi
    bad=0
    for shot in "${shots[@]}"; do
        frame="screenshots/${map}_${shot}.png"
        golden="tests/golden/${map}_${shot}.png"
        total=$((total + 1))
        if [ ! -s "$frame" ]; then
            fail "$map $shot: no frame written, see $out/$map.log"
            bad=1
        elif [ $update -eq 1 ]; then
            cp "$frame" "$golden"
        elif [ ! -f "$golden" ]; then
            fail "$map $shot: no golden $golden; run tools/visual_check.sh --update $map"
            bad=1
        elif ! python3 -I "$SHARED/visual_compare.py" "$golden" "$frame" "$out/${map}_${shot}_diff.png" | tee -a "$out/$map.compare" | grep -v '^ok'; then
            :
        fi
    done
    if [ $update -eq 0 ]; then
        grep '^FAIL' "$out/$map.compare" 2>/dev/null >>"$fails" && bad=1
        rm -f "$out/$map.compare"
    fi
    if [ $bad -eq 1 ]; then failed=$((failed + 1)); failed_maps+=("$map"); echo "map $map: FAIL"; else echo "map $map: ok"; fi
done

summary="visual: $((${#maps[@]} - failed))/${#maps[@]} maps ok, $total frames$([ $update -eq 1 ] && echo ' (goldens updated)')"
echo "$summary"
if [ $post -eq 1 ] && [ $update -eq 0 ]; then
    # qa-post.sh reads the "visual: N/M maps ok" line, the *_diff.png files and the *.mp4 clips (from each shot's .seq); it lives with the panel on dev01.
    log=$out/summary.log; cat "$fails" >"$log"
    for map in ${failed_maps[@]+"${failed_maps[@]}"}; do echo "map $map: FAIL" >>"$log"; done
    echo "$summary" >>"$log"
    rm -f "$out"/*.mp4; "$SHARED/seq_to_mp4.sh" screenshots "$out"
    tar -C "$out" -cf - summary.log $(cd "$out" && ls *_diff.png *.mp4 2>/dev/null) \
        | ssh dev01 "d=\$(mktemp -d) && tar -C \$d -xf - && QA_COMMIT=$(git rev-parse HEAD 2>/dev/null) ~/stack/nightly/scripts/qa-post.sh visual $GAME \$d/summary.log \$d; r=\$?; rm -rf \$d; exit \$r"
fi
[ $failed -eq 0 ]

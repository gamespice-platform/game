#!/usr/bin/env bash
# Captures short looping clips of the animations that changed since the last posted review and files them on the
# nightly panel's /reviews page (before = the clip posted last time, after = the new one, plus a filmstrip sheet).
# The shared script (gs-game/tools); a game's tools/capture_reviews.sh cds to its root and execs it, and
# tools/qa.conf supplies three functions:
#   review_items                  print the item ids (a weapon, a gait), one per line
#   review_fingerprint ITEM       print every input that decides how ITEM animates (files, rows); a changed hash = recapture
#   review_look KIND              (optional) one line on what to look for in a clip of that kind
#   review_capture OUTDIR ITEM... on a GPU box, write OUTDIR/<item>__<kind>.mp4 (kinds: reload, fire, walk, ...)
#
#   tools/capture_reviews.sh                 every item whose fingerprint changed since the last posted capture
#   tools/capture_reviews.sh --all           every item
#   tools/capture_reviews.sh pistol smg      these items, changed or not
#   tools/capture_reviews.sh --dry-run       list what would be captured
#   tools/capture_reviews.sh --no-post       capture into .godot/review-clips/ only
# State (the last posted clips, which become the next "before", and the fingerprints) is in $REVIEW_STATE
# (default ~/.local/state/gs-reviews/<game>). Key of the review: <game>-anim-<date>. Exit 1 if a clip is missing.
# Before anything is posted, a fresh judge (addons/gs_game/tools/gs_game_visual_judge.sh, docs/visual-judge-rubric.md)
# reads every clip and writes .godot/review-clips/judge/verdict.json. A clip is posted only when the judge says
# production_ready, or when each blocker/major defect has a filed nightly item; its look text is the verdict and the
# item's review verdict is the judge's. VISUAL_JUDGE_GIVE_UP=1 files the open defects (one nightly item each) so they
# can be posted as open.
# Bounded, non-repeating judging: at most REVIEW_MAX_ITEMS (default 4) changed items are captured and judged per run
# (the rest wait for the next one); an item whose fingerprint, or whose clips' sha256, equal those of its last judged
# verdict ($state/judged/<item>) is not judged again (a bad one still counts as a finding: exit 3, not filed again);
# VISUAL_JUDGE_FRESH=1 never reuses a stored verdict (and only a stored not-good one is ever reused, never a pass);
# a clip the judge could not judge is left unposted and retried next run (the run fails only if no clip was judged).
# Defects already filed are not filed again (VISUAL_JUDGE_FILED = $state/judge-filed.tsv, see the judge script).
# Exit: 0 every clip passed (or nothing to do), 3 findings (the judge gave up: every defect is filed in nightly and the
# clips are posted as open; the schedule reports it as findings), 1 a clip is missing, was refused (a defect without a
# nightly key) or something failed, 2 usage.
set -uo pipefail
SHARED=$(cd "$(dirname "$0")" && pwd)
ROOT=$PWD
GAME=$(basename "$ROOT")
[ -f tools/qa.conf ] || { echo "reviews: no tools/qa.conf in $ROOT" >&2; exit 2; }
# shellcheck disable=SC1091
. tools/qa.conf
declare -F review_items >/dev/null || { echo "reviews: tools/qa.conf has no review_items" >&2; exit 2; }

all=0 post=1 dry=0 items=()
for a in "$@"; do
    case $a in
        --all) all=1 ;;
        --no-post) post=0 ;;
        --dry-run) dry=1 ;;
        -*) echo "unknown option $a" >&2; exit 2 ;;
        *) items+=("$a") ;;
    esac
done
state=${REVIEW_STATE:-$HOME/.local/state/gs-reviews}/$GAME
work=.godot/review-clips
mkdir -p "$state/judged" "$work"
export VISUAL_JUDGE_FILED=${VISUAL_JUDGE_FILED:-$state/judge-filed.tsv}
max_items=${REVIEW_MAX_ITEMS:-4}
cached_bad=()
# $state/judged/<item>: line 1 the item's fingerprint, 2 the sha1 of its clips, 3 good|wrong (the last judge verdict).
cache_get() { sed -n "$2p" "$state/judged/$1" 2>/dev/null; }
clips_hash() { sha256sum -- "$work/$1__"*.mp4 2>/dev/null | cut -d' ' -f1 | sort | sha1sum | cut -c1-16; }
# VISUAL_JUDGE_FRESH=1 (a "done" check: three fresh judges) never reuses a stored verdict; only a stored "wrong" is ever
# reused, so a reused verdict can never count as a pass.
reuse_ok() { [ "$forced" = 0 ] && [ "$all" = 0 ] && [ "${VISUAL_JUDGE_FRESH:-0}" != 1 ]; }
finish() { [ ${#cached_bad[@]} -eq 0 ] || { echo "reviews: unchanged and still not production ready (judged before, already filed): ${cached_bad[*]}" >&2; exit 3; }; exit 0; }

declare -A sha reason
want=()
mapfile -t known < <(review_items)
[ ${#items[@]} -gt 0 ] && forced=1 || { forced=0; items=("${known[@]}"); }
for it in "${items[@]}"; do
    sha[$it]=$(review_fingerprint "$it" | sha1sum | cut -c1-12)
    old=$(cat "$state/$it.sha" 2>/dev/null || true)
    if [ "$forced" = 1 ] || [ "$all" = 1 ]; then want+=("$it"); reason[$it]="recaptured on request"
    elif [ -z "$old" ]; then want+=("$it"); reason[$it]="first capture"
    elif [ "$old" != "${sha[$it]}" ]; then want+=("$it"); reason[$it]="animation inputs changed ($old -> ${sha[$it]})"
    fi
done
# An item judged on these very inputs is not captured or judged again; its stored verdict still counts.
if reuse_ok; then
    kept=()
    for it in "${want[@]}"; do
        if [ "$(cache_get "$it" 1)" = "${sha[$it]}" ] && [ "$(cache_get "$it" 3)" = wrong ]; then
            echo "reviews: $it already judged on these inputs ($(cache_get "$it" 3)): not judged again"
            [ "$(cache_get "$it" 3)" = wrong ] && cached_bad+=("$it")
        else kept+=("$it"); fi
    done
    want=("${kept[@]}")
fi
if [ "$forced" = 0 ] && [ "$all" = 0 ] && [ ${#want[@]} -gt "$max_items" ]; then
    echo "reviews: capping at $max_items items per run; next run: ${want[*]:$max_items}"
    want=("${want[@]:0:$max_items}")
fi
echo "reviews: ${#want[@]} of ${#items[@]} items to capture: ${want[*]:-none}"
[ "$dry" = 1 ] && exit 0
[ ${#want[@]} -eq 0 ] && finish

rm -rf "${work:?}"/*
# The capture's own output is the GPU proof the judge requires (gpu.sh's "takes this frame" or Godot's "Using Device").
review_capture "$work" "${want[@]}" 2>&1 | tee "$work/capture.log"
[ "${PIPESTATUS[0]}" = 0 ] || echo "reviews: capture reported a failure, judging what exists" >&2
shopt -s nullglob
# A weapon the game's class loadout does not carry logs "<item>: not in hand, skipped": that is a deliberate skip, not a
# missing clip. Remember its fingerprint so it is not retried (and failed) every night, and judge only the rest.
kept=()
for it in "${want[@]}"; do
    if grep -qx -- "$it: not in hand, skipped" "$work/capture.log"; then
        echo "reviews: $it not carried by this game, skipped" >&2
        echo "${sha[$it]}" > "$state/$it.sha"
    else kept+=("$it"); fi
done
want=("${kept[@]}")
[ ${#want[@]} -gt 0 ] || { echo "reviews: nothing left to judge after the deliberate skips"; finish; }
[ -n "$(echo "$work"/*.mp4)" ] || { echo "reviews: no clips produced" >&2; exit 1; }
for it in "${want[@]}"; do
    f=("$work/${it}__reload.mp4"); [ -f "${f[0]}" ] || f=("$work/${it}__"*.mp4)
    [ -f "${f[0]:-}" ] && bash addons/gs_core/tools/gs_filmstrip.sh "${f[0]}" "$work/$it" --cols 4 --rows 3 --width 320 >/dev/null
done
# Clips byte-identical to the last judged ones need no new judge (the inputs changed, the animation did not).
if [ "$post" = 1 ] && reuse_ok; then
    kept=()
    for it in "${want[@]}"; do
        if [ "$(cache_get "$it" 3)" = wrong ] && [ "$(cache_get "$it" 2)" = "$(clips_hash "$it")" ]; then
            echo "reviews: $it clips are identical to the last judged ones ($(cache_get "$it" 3)): not judged again"
            [ "$(cache_get "$it" 3)" = wrong ] && cached_bad+=("$it")
            echo "${sha[$it]}" > "$state/$it.sha"; sed -i "1s/.*/${sha[$it]}/" "$state/judged/$it"
        else kept+=("$it"); fi
    done
    want=("${kept[@]}")
    [ ${#want[@]} -gt 0 ] || { echo "reviews: nothing new to judge"; finish; }
fi
[ "$post" = 1 ] || { echo "reviews: clips in $work (not posted)"; exit 0; }

# The fresh judge: never post on the capture's own reading.
judge=addons/gs_game/tools/gs_game_visual_judge.sh
[ -f "$judge" ] || judge=$SHARED/../addons/gs_game/tools/gs_game_visual_judge.sh
gate=$(dirname "$judge")/gs_game_visual_verdict.py
# Items the capture made no clip for are reported (and fail the run); the judge must see every clip it is asked about.
made=() missing=0
for it in "${want[@]}"; do
    f=("$work/${it}__"*.mp4)
    if [ -f "${f[0]:-}" ]; then made+=("$it"); else echo "reviews: no clip for $it" >&2; missing=1; fi
done
want=("${made[@]}")
export VISUAL_JUDGE_ARMS=0  # lab clips have no measured first-person layer
judge_args=(--clips "$work" --out "$work/judge" --subject "$GAME" --only "$(IFS=,; echo "${want[*]}")")
[ "${VISUAL_JUDGE_GIVE_UP:-0}" = 1 ] && judge_args+=(--give-up)
bash "$judge" "${judge_args[@]}"; jrc=$?
declare -A unjudged=()
if [ -f "$work/judge/unjudged.tsv" ]; then
    while IFS=$'\t' read -r ui uc; do unjudged[$ui/$uc]=1; done < "$work/judge/unjudged.tsv"
    echo "reviews: unjudged clips (not posted, retried next run): ${!unjudged[*]}" >&2
fi
case $jrc in
    0 | 1 | 3) ;;
    *) echo "reviews: the judge failed (exit $jrc): nothing posted" >&2; exit 1 ;;
esac

poster=$(mktemp); trap 'rm -f "$poster"' EXIT
if [ -f /home/core/stack/nightly/scripts/review-post.sh ]; then
    cat /home/core/stack/nightly/scripts/review-post.sh > "$poster"
else
    ssh -o BatchMode=yes dev01 'cat ~/stack/nightly/scripts/review-post.sh' > "$poster"
fi && chmod +x "$poster" || { echo "reviews: cannot fetch review-post.sh" >&2; exit 1; }
key="$GAME-anim-$(date +%F)"
commit=$(git rev-parse --short HEAD 2>/dev/null || echo "?")
"$poster" new "$key" "$GAME animation clips $(date +%F) (changed items, before/after)" >/dev/null || exit 1
fail=0 refused=0
for it in "${want[@]}"; do
    posted=0 item_says=good item_note= sent=() fail_prev=$fail refused_prev=$refused fail=0 gated=0 skipped=0
    for clip in "$work/${it}__"*.mp4; do
        kind=${clip##*__}; kind=${kind%.mp4}
        if [ -n "${unjudged[$it/$kind]:-}" ]; then skipped=$((skipped + 1)); continue; fi
        if ! judged=$(env -u VISUAL_JUDGE_TRANSCRIPTS python3 "$gate" "$work/judge/verdict.json" "$it" "$kind" --mp4 "$clip"); then
            echo "reviews: refusing $it $kind: $judged" >&2
            refused=$((refused + 1)); continue
        fi
        IFS=$'\t' read -r _ says look <<< "$judged"
        gated=$((gated + 1))
        [ "$says" = good ] || item_says=wrong
        item_note="$item_note$kind: ${look:0:600} "
        note="${reason[$it]}; $GAME@$commit"
        extra=()
        if grep -q -- --look "$poster"; then
            # ffprobe prints them in its own order: width, height, r_frame_rate (30/1), duration, nb_frames.
            m=$(ffprobe -v error -select_streams v:0 -show_entries stream=nb_frames,duration,width,height,r_frame_rate -of csv=p=0 "$clip" 2>/dev/null)
            IFS=, read -r w h rate dur nf <<< "$m"
            fps=$(awk -F/ '$2 > 0 {printf "%g", $1 / $2}' <<< "$rate")
            extra=(--look "$look"
                   --metrics "{\"fps\":\"${fps:-?}\",\"frames\":\"$nf\",\"seconds\":\"$(printf "%.1f" "${dur:-0}")\",\"size\":\"${w}x${h}\"}")
        fi
        if [ -f "$state/${it}__$kind.mp4" ]; then
            "$poster" media "$key" "$it" "$state/${it}__$kind.mp4" --slot clip --variant before --label "$kind" --title "$kind before" "${extra[@]}" >/dev/null || fail=1
        else
            note="$note; no earlier clip to compare"
        fi
        "$poster" media "$key" "$it" "$clip" --slot clip --variant after --label "$kind" --title "$kind after" --note "$note" "${extra[@]}" >/dev/null && { posted=1; sent+=("$clip"); } || fail=1
    done
    [ -f "$work/${it}_sheet.png" ] && { "$poster" media "$key" "$it" "$work/${it}_sheet.png" --slot filmstrip --variant after --label "reload" >/dev/null || fail=1; }
    if [ "$posted" = 1 ]; then
        sudo -u core /home/core/stack/nightly/bin/nightly review verdict "$key" "$it" "$item_says" --note "${item_note:0:1500}" >/dev/null 2>&1 ||
            /home/core/stack/nightly/bin/nightly review verdict "$key" "$it" "$item_says" --note "${item_note:0:1500}" >/dev/null || fail=1
        # Only the clips that were posted become the next "before"; the fingerprint is kept only when all were.
        for clip in "${sent[@]}"; do cp "$clip" "$state/"; done
        all_clips=("$work/${it}__"*.mp4)
        [ "${#sent[@]}" = "${#all_clips[@]}" ] && echo "${sha[$it]}" > "$state/$it.sha"
    fi
    # The item's verdict is stored once every clip was judged, gated and posted: an unchanged item is not judged again.
    if [ "$fail" = 0 ] && [ "$refused" = "$refused_prev" ] && [ "$skipped" = 0 ] && [ "$gated" -gt 0 ]; then
        printf '%s\n%s\n%s\n' "${sha[$it]}" "$(clips_hash "$it")" "$item_says" > "$state/judged/$it"
    fi
    fail=$((fail | fail_prev))
done
echo "reviews: posted to $key ($([ $fail = 0 ] && echo ok || echo "with failures"); $refused clips refused without a passing or filed verdict): ${QA_URL:-http://x-tmc-dev01:3010}/reviews"
[ "$refused" = 0 ] || fail=1
[ "$missing" = 0 ] || fail=1
# The judge gave up (exit 3) and every clip was posted: the defects are in nightly, so this is a finding, not a failure.
[ "$fail" = 0 ] && { [ "$jrc" = 3 ] || [ ${#cached_bad[@]} -gt 0 ]; } && exit 3
exit $fail

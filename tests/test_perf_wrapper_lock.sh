#!/usr/bin/env bash
# gs_game_perf_lock.sh: two wrappers on one --out take turns; a stale lock file blocks nobody; gs_game_perf.sh uses it before truncating its log.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
tools="$here/addons/gs_game/tools"
tmp=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT
fail=0
check() { if eval "$2"; then echo "  ok    $1"; else echo "  FAIL  $1"; fail=1; fi; }
holder() { # holds REPORT's lock for N seconds, then exits
	bash -c ". '$tools/gs_game_perf_lock.sh'; perf_lock '$1' 5 && touch '$tmp/held' && sleep '$2'" &
}
holder "$tmp/a.json" 3
for _ in $(seq 50); do [[ -e $tmp/held ]] && break; sleep 0.1; done
check "the first run holds the lock" "[ -e $tmp/held ]"
bash -c ". '$tools/gs_game_perf_lock.sh'; perf_lock '$tmp/a.json' 1" 2>"$tmp/err"; rc=$?
check "a second run on the same --out times out while the first runs (rc $rc)" "[ $rc -ne 0 ] && grep -q 'another run is writing' $tmp/err"
bash -c ". '$tools/gs_game_perf_lock.sh'; perf_lock '$tmp/b.json' 1"; rc=$?
check "a run on another --out does not wait (rc $rc)" "[ $rc -eq 0 ]"
start=$SECONDS
bash -c ". '$tools/gs_game_perf_lock.sh'; perf_lock '$tmp/a.json' 20"; rc=$?
check "a second run goes on when the first ends (rc $rc, $((SECONDS - start)) s)" "[ $rc -eq 0 ] && [ $((SECONDS - start)) -ge 1 ]"
wait
check "a lock file left behind by a finished run blocks nobody" "[ -e $tmp/a.lock ] && bash -c \". '$tools/gs_game_perf_lock.sh'; perf_lock '$tmp/a.json' 1\""
check "gs_game_perf.sh takes the lock before it truncates its log" "awk '/perf_lock /{l=NR} /^: > \"\\\$log\"/{t=NR} END{exit !(l && t && l<t)}' '$tools/gs_game_perf.sh'"
[ $fail -eq 0 ] && echo "all ok" || { echo "FAILED"; exit 1; }

#!/usr/bin/env bash
# One perf wrapper per report path at a time (source it, do not run it).
# gs_game_perf.sh derives its log from --out and truncates it on start; two wrappers given the same --out cut each other's log
# and one of them then found no PERF_REPORT_V1 in it (exit 1, a 2026-12-17 run lost twice). The second now waits for the first.
#
# perf_lock REPORT [WAIT_S]: takes an exclusive lock on REPORT's sibling .lock file for the life of the calling shell, waiting up
# to WAIT_S seconds (default $PERF_LOCK_WAIT or 3600; 0 waits for ever). Returns 0 with the lock held, 1 on a timeout.
# The lock is on an open descriptor, so it goes when the shell does, however it ends; a stale file never blocks.

perf_lock() {
	local report=$1 wait=${2:-${PERF_LOCK_WAIT:-3600}} lock
	lock="${report%.json}.lock"
	exec {PERF_LOCK_FD}>"$lock" || return 1
	if flock -n "$PERF_LOCK_FD"; then
		return 0
	fi
	echo "perf: another run is writing ${report%.json}.*; waiting for it (up to ${wait}s, 0 = for ever)" >&2
	if [[ $wait == 0 ]]; then
		flock "$PERF_LOCK_FD"
	else
		flock -w "$wait" "$PERF_LOCK_FD"
	fi
}

#!/usr/bin/env bash
# A game's soak: its perf bench run for minutes, then the tick-cost curve per window and a flat-or-fail verdict (gs_game_soak_curve.py).
# A game's tools/soak_curve.sh is
#   exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_soak.sh" "$@"
# Usage: tools/soak_curve.sh [--seconds 660] [--window 30] [--warmup 60] [--max-growth 1.25] [--json OUT] [-- tools/perf_bench.sh args]
# The bench is PERF_SOAK_BENCH (default tools/perf_bench.sh next to the game); PERF_SOAK_ARGS are its default args (the game's preset:
# map, mode, --sim-host 1). The bench must print SIM_HOST_TICK lines (a game's sim host does); SOAK_SAMPLE lines add memory, node and counter columns.
# --log FILE skips the bench and judges a log already written (a dedicated server run through gs-bootstrap's gpu.sh, which prints the same lines).
# Exit: the curve's (0 flat, 1 grew, 2 too short), else the bench's own failure.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
game=$(cd "${PERF_SOAK_PROJECT:-$here/../../..}" && pwd)
seconds=660 window=30 warmup=60 growth=1.25 json="" logfile=""
while [[ $# -gt 0 ]]; do
	case $1 in
		--seconds) seconds=$2; shift 2 ;;
		--window) window=$2; shift 2 ;;
		--warmup) warmup=$2; shift 2 ;;
		--max-growth) growth=$2; shift 2 ;;
		--json) json=$2; shift 2 ;;
		--log) logfile=$2; shift 2 ;;
		--) shift; break ;;
		*) break ;;
	esac
done
args=(--window "$window" --warmup "$warmup" --max-growth "$growth")
[[ -z $json ]] || args+=(--json "$json")
if [[ -n $logfile ]]; then
	exec python3 -I "$here/gs_game_soak_curve.py" "$logfile" "${args[@]}"
fi
bench=${PERF_SOAK_BENCH:-$game/tools/perf_bench.sh}
out=$(mktemp)
trap 'rm -f "$out"' EXIT
# shellcheck disable=SC2086
bash "$bench" ${PERF_SOAK_BOX_ARGS:-} ${PERF_SOAK_ARGS_BEFORE:---tag soak} -- ${PERF_SOAK_ARGS:-} "$@" --seconds "$seconds" 2>&1 | tee "$out"
rc=${PIPESTATUS[0]}
log=$(sed -n 's/.* -> \(\/.*\.log\)$/\1/p' "$out" | tail -1)
[[ -n $log && -f $log ]] || { echo "soak: no bench log found (bench exit $rc)" >&2; exit $((rc != 0 ? rc : 4)); }
python3 -I "$here/gs_game_soak_curve.py" "$log" "${args[@]}"

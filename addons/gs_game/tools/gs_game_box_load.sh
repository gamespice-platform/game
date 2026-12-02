#!/usr/bin/env bash
# Box load sampling shared by gs_game_perf_bench.sh, gs_game_perf.sh and tools/perf_budget.sh (source it, do not run it).
# A sample is "load1 cores godot_procs heavy_procs gpu_util%" (gpu -1 without nvidia-smi), or "unknown" when the box does not answer.
# box_load_record writes the PERF_BENCH_LOAD {json} line (box, before, after, binary, noisy) that gs_game_perf_bench_compare.py
# prints and that gs_game_perf.sh / perf_budget.sh stamp into the report as its "box_load" section.
# BOX is staging, staging02, ph (gpu.sh's hosts, over ssh with GPU_KEY) or local (this machine, no ssh).

box_load_host() {
	case $1 in
		staging) echo gamedev@staging.deacon.internal ;;
		staging02) echo gamedev@staging02.deacon.internal ;;
		ph) echo gamedev@ph-tmc-dev.deacon.internal ;;
		*) echo "${GPU_HOST:-}" ;;
	esac
}

# box_load_sample BOX: prints one sample.
box_load_sample() {
	local box=$1 host out
	# shellcheck disable=SC2016  # expanded where it runs
	local probe='g=$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits 2>/dev/null | head -1)
		echo "$(cut -d" " -f1 /proc/loadavg) $(nproc) $(ps -eo comm= | grep -c "^godot") $(ps -eo comm= | grep -c "^heavy") ${g:--1}"'
	if [[ $box == local ]]; then
		out=$(bash -c "$probe" 2>/dev/null) || out=""
	else
		host=$(box_load_host "$box")
		[[ -n $host ]] || { echo unknown; return; }
		out=$(timeout -k 3 15 ssh -i "${GPU_KEY:-$HOME/.ssh/gpu-laptop}" -o BatchMode=yes -o ConnectTimeout=8 "$host" "$probe" 2>/dev/null) || out=""
	fi
	[[ $out =~ ^[0-9.]+\ [0-9]+\ [0-9]+\ [0-9]+\ -?[0-9]+$ ]] && echo "$out" || echo unknown
}

# box_load_record LOG BEFORE AFTER BOX BINARY: appends PERF_BENCH_LOAD {json} to LOG. BINARY is release, editor-debug or editor.
box_load_record() {
	python3 -I - "$@" <<'PY'
import json, sys
log, before, after, box, binary = sys.argv[1:6]
def parse(s):
	if s == "unknown":
		return "unknown"
	l1, cores, godot, heavy, gpu = s.split()
	return {"load1": float(l1), "cores": int(cores), "godot_procs": int(godot), "heavy_procs": int(heavy), "gpu_util": int(gpu)}
rec = {"box": box, "before": parse(before), "after": parse(after), "binary": binary}
good = [x for x in (rec["before"], rec["after"]) if isinstance(x, dict)]
rec["noisy"] = bool(good) and max(x["load1"] for x in good) > good[0]["cores"] * 0.5
with open(log, "a") as f:
	f.write("PERF_BENCH_LOAD " + json.dumps(rec) + "\n")
PY
}

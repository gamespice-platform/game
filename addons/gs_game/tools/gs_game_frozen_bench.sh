#!/usr/bin/env bash
# One frozen server-tick benchmark any game shares: the same box, scene, bots, warmup, window and seed every time, so two
# numbers from two dates (or an old tag and today's main) are comparable. Run as gamedev:
#   gs_game_frozen_bench.sh <game> <preset> [-n 3] [--dir CHECKOUT] [--box staging02] [--label L] [--ingest] [--list]
# The preset line (gs_game_frozen_bench.presets beside this script: game, preset, repo, warmup, seconds, seed, scene, args)
# fixes everything but the checkout. --dir picks the checkout (default: the repo under GODOT_ROOT, /home/gamedev/godot), e.g. a
# worktree of an old tag. Each run is a release export on the box (gpu.sh run, GPU_RELEASE=1, headless) of
# qa/gs_game_tick_probe.tscn, which loads the preset's scene, waits the warmup and measures the window (TICK_PROBE line).
# A checkout without the probe (an old tag, or a game whose gs_game link predates it) gets a copy in its tools/ first.
# Prints one line per run and FROZEN_BENCH {json}: medians over the runs of tick p50/p99 ms, CPU ms per tick, RSS, and the load
# before and after each run. Refuses, exit 3, when the box's load1 is over FROZEN_BENCH_MAX_LOAD (default 5) before a run (it
# waits up to FROZEN_BENCH_LOAD_WAIT seconds, default 0, for it to drop), and exit 4 when the checkout's fingerprint
# (gs_game_perf_bench_compare.py --tree: commit, dirty files, each addon/content link at its rev) changes during the runs:
# an addon moved under it, so the runs measured two trees. Exit 5 when a link the main checkout has is missing, unless
# FROZEN_BENCH_ALLOW_MISSING_LINKS=1 (an old tag whose addons had other names: the fingerprint is still taken and compared).
# Exit 6 when a native library the checkout loads is not the one its .gitignore pins (gs-bootstrap natives_pin.sh --link relinks
# a stale link first): 2026-12-05 the fc bench exported gs-sim v0.2.12 under a v0.2.45 pin and ran the server tick in script.
# The runs measure an immutable snapshot (gs_game_bench_snapshot.py), so another agent editing a linked addon mid-run cannot
# refuse (exit 4) or contaminate them; FROZEN_BENCH_ADDON_REV (default origin/main) picks the rev every git link is exported at,
# FROZEN_BENCH_SNAPSHOT=0 benches the live checkout. The fingerprint keeps the game commit and each link's repo@rev as benched,
# plus "live_links" (what the checkout was linked to) for provenance.
# --ingest (or FROZEN_BENCH_INGEST=1; off by default) then turns the result into a perf report v1.1 with gs-profiler's
# tools/frozen_bench_to_perf.py (FROZEN_BENCH_CONVERTER; --role server, game id = <game>), saves it as <logs>/<stamp>-<game>-<preset>-<label>.perf.json
# and runs `nightly perf ingest FILE --game <game> --role server` (FROZEN_BENCH_NIGHTLY names another command). The converter is checked
# before the first run; a failed conversion or ingest exits 7 after the FROZEN_BENCH line is printed.
# Logs: FROZEN_BENCH_LOGS (default /home/gamedev/perf-bench/frozen), one per run plus the summary.
set -euo pipefail

self=$(cd "$(dirname "$0")" && pwd)
presets=${FROZEN_BENCH_PRESETS:-$self/gs_game_frozen_bench.presets}
gpu=${GPU_SH:-/home/gamedev/godot/gs-bootstrap/tools/gpu.sh}
root=${GODOT_ROOT:-/home/gamedev/godot}
logs=${FROZEN_BENCH_LOGS:-/home/gamedev/perf-bench/frozen}
max_load=${FROZEN_BENCH_MAX_LOAD:-5}
load_wait=${FROZEN_BENCH_LOAD_WAIT:-0}
allow_missing=${FROZEN_BENCH_ALLOW_MISSING_LINKS:-0}
ingest=${FROZEN_BENCH_INGEST:-0}
converter=${FROZEN_BENCH_CONVERTER:-$root/gs-profiler/tools/frozen_bench_to_perf.py}
nightly_cmd=${FROZEN_BENCH_NIGHTLY:-nightly}
box=staging02 n=3 dir="" label=""

usage() { sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
if [[ ${1:-} == --list ]]; then
	command grep -v -E '^[[:space:]]*(#|$)' "$presets" | awk '{printf "%-10s %-12s %s\n", $1, $2, $3}'
	exit 0
fi
[[ $# -ge 2 ]] || usage
game=$1 preset=$2
shift 2
while [[ $# -gt 0 ]]; do
	case $1 in
		-n) n=$2; shift 2 ;;
		--dir) dir=$2; shift 2 ;;
		--box) box=$2; shift 2 ;;
		--label) label=$2; shift 2 ;;
		--ingest) ingest=1; shift ;;
		*) echo "frozen_bench: unknown option $1" >&2; usage ;;
	esac
done

line=$(awk -v g="$game" -v p="$preset" '$1 == g && $2 == p {print; exit}' "$presets")
[[ -n $line ]] || { echo "frozen_bench: no preset '$game $preset' in $presets (--list)" >&2; exit 2; }
read -r _ _ repo warmup seconds seed scene rest <<< "$line"
read -ra scene_args <<< "${rest:-}"
dir=$(cd "${dir:-$root/$repo}" && pwd)
label=${label:-$(git -C "$dir" describe --tags --always 2>/dev/null || basename "$dir")}
mkdir -p "$logs"
if [[ $ingest == 1 && ! -f $converter ]]; then
	echo "frozen_bench: --ingest needs the converter $converter (FROZEN_BENCH_CONVERTER)" >&2
	exit 2
fi

# shellcheck source=gs_game_box_load.sh
. "$self/gs_game_box_load.sh"

natives_pin=${NATIVES_PIN_SH:-$(dirname "$gpu")/natives_pin.sh}
"$natives_pin" --link "$dir" || { echo "frozen_bench: refusing $dir: a native library is not the pinned one (exit 6)" >&2; exit 6; }

fingerprint() {
	local tree rc=0
	tree=$(python3 -B "$self/gs_game_perf_bench_compare.py" --tree "$dir" 2>/dev/null) || rc=$?
	if ((rc != 0)) && [[ $allow_missing != 1 || -z $tree ]]; then
		return 1
	fi
	printf '%s\n' "$tree" | python3 -I -c '
import json, sys
t = json.load(sys.stdin)
print(json.dumps({k: t.get(k) for k in ("commit", "content", "links", "env", "dirty")}, sort_keys=True))'
}
fp_live=$(fingerprint) || { echo "frozen_bench: refusing $dir: a link its main checkout has is missing (exit 5)" >&2; exit 5; }

# The run measures an immutable snapshot, never the live checkout: its addon and content links point into shared checkouts
# other agents edit (2026-12-14: arena-weapons moved and went +dirty under two benches, exit 4 twice). The snapshot is the
# game's committed HEAD plus every git link exported at FROZEN_BENCH_ADDON_REV (default origin/main) from a shared cache
# (gs_game_bench_snapshot.py); the manifest keeps what was linked live and what was benched, for the ledger.
# FROZEN_BENCH_SNAPSHOT=0 benches the live checkout as before (exit 4 when its fingerprint moves).
manifest=""
snap_root=""
if [[ ${FROZEN_BENCH_SNAPSHOT:-1} == 1 ]]; then
	snap_root=$(mktemp -d "${FROZEN_BENCH_SNAP_DIR:-$logs}/.snap-XXXXXX")
	trap 'rm -rf "$snap_root"' EXIT
	manifest=$(python3 -B "$self/gs_game_bench_snapshot.py" "$dir" "$snap_root") \
		|| { echo "frozen_bench: could not build the snapshot of $dir" >&2; rm -rf "$snap_root"; exit 2; }
	dir=$(python3 -I -c 'import json,sys; print(json.load(sys.stdin)["snapshot"])' <<< "$manifest")
	echo "frozen_bench: benching the snapshot $dir (links at ${FROZEN_BENCH_ADDON_REV:-origin/main}, game HEAD)" >&2
fi

# The probe the run starts: the checkout's own when its gs_game has it, else a copy in tools/ (cp -p keeps the mtime, so
# gpu.sh's release cache key does not change from one bench to the next).
probe=res://addons/gs_game/qa/gs_game_tick_probe.tscn
if [[ ! -f $dir/addons/gs_game/qa/gs_game_tick_probe.gd ]] || ! cmp -s "$dir/addons/gs_game/qa/gs_game_tick_probe.gd" "$self/../qa/gs_game_tick_probe.gd"; then
	mkdir -p "$dir/tools"
	cmp -s "$self/../qa/gs_game_tick_probe.gd" "$dir/tools/gs_game_tick_probe.gd" || cp -p "$self/../qa/gs_game_tick_probe.gd" "$dir/tools/gs_game_tick_probe.gd"
	if ! command grep -q 'res://tools/gs_game_tick_probe.gd' "$dir/tools/gs_game_tick_probe.tscn" 2>/dev/null; then
		sed 's|res://addons/gs_game/qa/gs_game_tick_probe.gd|res://tools/gs_game_tick_probe.gd|' "$self/../qa/gs_game_tick_probe.tscn" > "$dir/tools/gs_game_tick_probe.tscn"
		touch -r "$dir/tools/gs_game_tick_probe.gd" "$dir/tools/gs_game_tick_probe.tscn"
	fi
	probe=res://tools/gs_game_tick_probe.tscn
	echo "frozen_bench: probe staged in $dir/tools (the checkout's gs_game lacks this version of it)" >&2
fi

fp0=$(fingerprint) || { echo "frozen_bench: refusing $dir: the snapshot is incomplete (exit 5)" >&2; exit 5; }

# Waits for load1 <= max_load (up to load_wait s); prints the sample, returns 1 when it stays high.
load_gate() {
	local s deadline=$((SECONDS + load_wait))
	while :; do
		s=$(box_load_sample "$box")
		if [[ $s != unknown ]] && awk -v l="${s%% *}" -v m="$max_load" 'BEGIN {exit !(l <= m)}'; then
			echo "$s"; return 0
		fi
		((SECONDS < deadline)) || { echo "$s"; return 1; }
		sleep 15
	done
}

stamp=$(date +%Y%m%d-%H%M%S)
runs=()
for i in $(seq 1 "$n"); do
	log=$logs/$stamp-$box-$game-$preset-$label-$i.log
	if ! lb=$(load_gate); then
		echo "frozen_bench: REFUSED: $box load1 ${lb%% *} > $max_load before run $i (FROZEN_BENCH_LOAD_WAIT=$load_wait s)" >&2
		exit 3
	fi
	echo "frozen_bench: $game $preset run $i/$n on $box ($label, load1 ${lb%% *}) -> $log" >&2
	GODOT_ROOT=$(dirname "$dir") GPU_BOX=$box GPU_RELEASE=1 GPU_XORG=0 GPU_TIMEOUT=${GPU_TIMEOUT:-$((warmup + seconds + 600))} \
		"$gpu" run "$(basename "$dir")" --headless "$probe" -- \
		"--probe-scene=$scene" --probe-warmup "$warmup" --probe-seconds "$seconds" --probe-seed "$seed" "${scene_args[@]}" \
		> "$log" 2>&1 || echo "frozen_bench: run $i exited $? (see $log)" >&2
	la=$(box_load_sample "$box")
	box_load_record "$log" "$lb" "$la" "$box" release
	fp=$(fingerprint) || fp=missing
	if [[ $fp != "$fp0" ]]; then
		echo "frozen_bench: REFUSED: the checkout's fingerprint changed during run $i (an addon or content link moved); the runs measured two trees" >&2
		diff <(tr ',' '\n' <<< "$fp0") <(tr ',' '\n' <<< "$fp") >&2 || true
		exit 4
	fi
	command grep -q '^TICK_PROBE ' "$log" || { echo "frozen_bench: run $i printed no TICK_PROBE line:" >&2; tail -15 "$log" >&2; exit 1; }
	runs+=("$log")
done

summary=$(mktemp)
trap 'rm -f "$summary"; [[ -z $snap_root ]] || rm -rf "$snap_root"' EXIT
python3 -I - "$game" "$preset" "$label" "$box" "$dir" "$fp0" "$line" "$manifest" "${runs[@]}" <<'PY' | tee "$summary"
import json, statistics, sys
game, preset, label, box, d, fp, line, manifest, *logs = sys.argv[1:]
fp = json.loads(fp)
if manifest:  # provenance of the snapshot: the game's commit and each link's repo@rev (what was benched), not the snapshot's own
	m = json.loads(manifest)
	fp.update(commit=m["commit"], dirty=0, links={k: v["state"] for k, v in m["links"].items()}, snapshot=True,
		live_links={k: v.get("live") for k, v in m["links"].items() if v.get("live")}, game_dirty_not_benched=m["game_dirty_not_benched"])
rows = []
for path in logs:
	probe = load = None
	for l in open(path, errors="replace"):
		if l.startswith("TICK_PROBE "):
			probe = json.loads(l[11:])
		elif l.startswith("PERF_BENCH_LOAD "):
			load = json.loads(l[16:])
	ld = lambda k: load[k]["load1"] if load and isinstance(load.get(k), dict) else None
	r = {"tick_p50": probe["tick_ms"]["p50"], "tick_p99": probe["tick_ms"]["p99"], "tick_mean": probe["tick_ms"]["mean"],
		"script_p50": probe.get("script_ms", {}).get("p50", -1.0),
		"cpu_ms_per_tick": probe["cpu_ms_per_tick"], "tick_hz": probe["tick_hz"], "rss_mb": probe["rss_mb"],
		"rss_peak_mb": probe["rss_peak_mb"], "load_before": ld("before"), "load_after": ld("after"), "log": path}
	rows.append(r)
	print("frozen_bench: run %d  tick p50 %.2f  p99 %.2f  mean %.2f ms  scripts p50 %.2f ms  cpu %.2f ms/tick  %.1f Hz  rss %.0f MB  load %s -> %s" % (
		len(rows), r["tick_p50"], r["tick_p99"], r["tick_mean"], r["script_p50"], r["cpu_ms_per_tick"], r["tick_hz"], r["rss_mb"],
		r["load_before"], r["load_after"]))
med = lambda k: round(statistics.median(r[k] for r in rows), 3)
out = {"game": game, "preset": preset, "label": label, "box": box, "dir": d, "n": len(rows), "preset_line": line,
	"tick_p50_ms": med("tick_p50"), "tick_p99_ms": med("tick_p99"), "tick_mean_ms": med("tick_mean"), "script_p50_ms": med("script_p50"),
	"cpu_ms_per_tick": med("cpu_ms_per_tick"), "tick_hz": med("tick_hz"), "rss_mb": med("rss_mb"), "rss_peak_mb": med("rss_peak_mb"),
	"load_before": [r["load_before"] for r in rows], "load_after": [r["load_after"] for r in rows],
	"fingerprint": fp, "logs": [r["log"] for r in rows]}
print("FROZEN_BENCH " + json.dumps(out))
PY

if [[ $ingest == 1 ]]; then
	report=$logs/$stamp-$game-$preset-$label.perf.json
	python3 -I "$converter" "$summary" --out "$report" --game-id "$game" --role server \
		|| { echo "frozen_bench: --ingest: the converter failed on this result" >&2; exit 7; }
	"$nightly_cmd" perf ingest - --game "$game" --role server --platform native --label "$label" < "$report" \
		|| { echo "frozen_bench: --ingest: '$nightly_cmd perf ingest' failed (report kept: $report)" >&2; exit 7; }
	echo "frozen_bench: ingested $report" >&2
fi

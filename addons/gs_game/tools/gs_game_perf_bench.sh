#!/usr/bin/env bash
# A game's benchmark (tools/perf_bench.tscn, a GSGamePerfBench) on a GPU box, windowed with real rendering (gpu.sh run: Xvfb +
# Vulkan on the NVIDIA card), and its per-system table against a reference profile. A game's tools/perf_bench.sh is
#   exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_perf_bench.sh" "$@"
# (set PERF_BENCH_REF first for the game's own reference profile). Run as gamedev, from a checkout:
#   tools/perf_bench.sh [--box staging02] [--headless] [-d] [--compat] [--release] [--audio-driver NAME] [--tag T] [--ref owner.json] [-- perf_bench args]
#   tools/perf_bench.sh --ab DIR_A DIR_B [-n 3] [--aa] [--box staging02] [--compat] [--release] [-- perf_bench args]
# --ab runs A,B,A,B... (n each) on one pinned box and prints per-system mean deltas.
# A run whose world was inert (nodes_added ~0 AND under 3 movers: no match, no fights, nothing moving) is flagged WARN,
# and the summary prints INVALID and exits 3; --ab will not rank an inert side. A mover is a Node3D subtree that went
# more than 1 m during the run, so a round that adds no nodes (a deathrun, a prop hunt) still counts as playing.
# PERF_BENCH_INERT_PER_TICK (default 0.05 nodes per tick) and PERF_BENCH_LIVE_MOVERS (default 3) set the limits.
# DIR may carry extra bench args after "::", e.g. ~/wt/game-fatal-contact-x::--bots 15.
# -d runs Godot with -d (debug build behaviour: script function timings for "-- --script-top N"); its
# frame times are not comparable with a run without it, so --ab passes it to both sides.
# --release benches a release export (what players run; ~27% faster client frame than the editor binary, FC 2026-11-13) instead
# of the editor binary: gpu.sh exports it once per content key behind a dispatcher main scene and caches it (GPU_RELEASE=1,
# tools/gpu-release-export.sh in GameSpice Bootstrap); -d is editor-only and refused with it. Logs get a -release suffix.
# Each run also logs PERF_BENCH_LOAD (box loadavg before/after over ssh, cores, godot/heavy procs, GPU %, binary); the summary prints it,
# flags a run NOISY (load1 > cores/2) and --ab/compare warn when two runs differ more than 2x in load or in binary.
# Each run also logs PERF_BENCH_TREE (gs_game_perf_bench_compare.py --tree: commit, dirty files, each linked addon/content
# checkout at its rev, a path+size hash of the tree, an env hash), and the bench refuses (exit 5) a checkout that lacks a link
# its main checkout has: a ZZ worktree without its git-ignored maps link loaded another map and read 2x slower (2026-12-02).
# PERF_BENCH_ALLOW_MISSING_LINKS=1 runs it anyway. --ab then prints FINGERPRINT MISMATCH and exits 4 when the runs differ in
# links, map, env or box (--aa: also commit and content; for an A/A run); compare.py --help has --allow-diff.
# --audio-driver NAME (or PERF_BENCH_AUDIO, which reaches a run started by gs_game_perf.sh) is Godot's own option, given to both
# --ab sides; "default" leaves the engine to choose. staging has no audio sink and a windowed run hangs there, so its default is Dummy.
# --compat draws with gl_compatibility on OpenGL (the browser shell's renderer) instead of Forward+ on Vulkan; both --ab sides.
set -euo pipefail

here=$(cd "${PERF_BENCH_PROJECT:-$(dirname "$0")/../../..}" && pwd)
self=$(dirname "$0")
gpu=${GPU_SH:-/home/gamedev/godot/gs-bootstrap/tools/gpu.sh}
box=staging02
headless=0
debug=0
compat=0
release=0
audio=${PERF_BENCH_AUDIO:-}
tag=""
ref=${PERF_BENCH_REF:-}
logs=${PERF_BENCH_LOGS:-/home/gamedev/perf-bench}
ab=0 aa=0 n=3 dir_a="" dir_b=""
while [[ $# -gt 0 ]]; do
	case $1 in
		--box) box=$2; shift 2 ;;
		--headless) headless=1; shift ;;
		-d|--debug) debug=1; shift ;;
		--compat) compat=1; shift ;;
		--release) release=1; shift ;;
		--audio-driver) audio=${2:?perf_bench: --audio-driver needs a name}; shift 2 ;;
		--tag) tag=$2; shift 2 ;;
		--ref) ref=$2; shift 2 ;;
		--ab) ab=1; dir_a=$2; dir_b=$3; shift 3 ;;
		--aa) aa=1; shift ;;
		-n) n=$2; shift 2 ;;
		--) shift; break ;;
		*) echo "perf_bench: unknown option $1" >&2; exit 2 ;;
	esac
done
[[ $release == 1 && $debug == 1 ]] && { echo "perf_bench: -d needs the editor binary, not --release" >&2; exit 2; }
[[ -z $audio && $box == staging ]] && audio=Dummy
mkdir -p "$logs"
export GPU_RELEASE=$release
# Present through a headless Xorg, not Xvfb (gpu.sh ensure_xorg): about 10 ms/frame less on the NVIDIA driver. GPU_XORG=0 for Xvfb.
export GPU_XORG=${GPU_XORG:-1}

# Box load before and after a run (PERF_BENCH_LOAD line in the log): box_load_sample / box_load_record, shared with gs_game_perf.sh
# and tools/perf_budget.sh. gs_game_perf_bench_compare.py prints it, flags a run noisy and warns on an A/B load skew.
# shellcheck source=gs_game_box_load.sh
. "$self/gs_game_box_load.sh"

# One run of the checkout $1 (extra bench args after ::) on $box; prints the log path.
run_one() {
	local spec=$1 label=$2 dir extra=() log
	shift 2
	dir=${spec%%::*}
	[[ $spec == *::* ]] && read -ra extra <<< "${spec#*::}"
	dir=$(cd "$dir" && pwd)
	log="$logs/$(date +%Y%m%d-%H%M%S)-$box-$(basename "$dir")-$label$([[ $headless == 1 ]] && echo -headless)$([[ $debug == 1 ]] && echo -d)$([[ $compat == 1 ]] && echo -compat)$([[ $release == 1 ]] && echo -release).log"
	local hl=()
	[[ $headless == 1 ]] && hl=(--headless)
	[[ $debug == 1 ]] && hl+=(-d)
	[[ $compat == 1 ]] && hl+=(--rendering-method gl_compatibility --rendering-driver opengl3)
	[[ -n $audio && $audio != default ]] && hl+=(--audio-driver "$audio")
	echo "perf_bench: $label on $box${audio:+ (audio $audio)}: $(basename "$dir") ${extra[*]:-} -> $log" >&2
	# The checkout's fingerprint; a missing link (no maps: the game falls back to another map) refuses the run.
	local tree
	if ! tree=$(python3 -B "$self/gs_game_perf_bench_compare.py" --tree "$dir"); then
		[[ ${PERF_BENCH_ALLOW_MISSING_LINKS:-0} == 1 ]] || { echo "perf_bench: refusing $dir (exit 5)" >&2; return 5; }
		echo "perf_bench: running $dir with links missing (PERF_BENCH_ALLOW_MISSING_LINKS=1)" >&2
	fi
	# A direct gpu.sh route must run on the pinned native libraries, as the frozen bench does (natives_pin.sh --link).
	"${NATIVES_PIN_SH:-$(dirname "$gpu")/natives_pin.sh}" --link "$dir" || { echo "perf_bench: refusing $dir: a native library is not the pinned one (exit 6)" >&2; return 6; }
	# gpu.sh takes a project under GODOT_ROOT by name: the checkout's parent and its own name.
	local lb la
	lb=$(box_load_sample "$box")
	GODOT_ROOT=$(dirname "$dir") GPU_BOX=$box GPU_TIMEOUT=${GPU_TIMEOUT:-900} \
		"$gpu" run "$(basename "$dir")" "${hl[@]}" "${PERF_BENCH_SCENE:-res://tools/perf_bench.tscn}" -- --tag "$label" "$@" "${extra[@]}" \
		> "$log" 2>&1 || echo "perf_bench: run exited $? (see $log)" >&2
	la=$(box_load_sample "$box")
	box_load_record "$log" "$lb" "$la" "$box" "$([[ $release == 1 ]] && echo release || { [[ $debug == 1 ]] && echo editor-debug || echo editor; })"
	echo "PERF_BENCH_TREE $tree" >> "$log"
	grep -q '^PERF_BENCH_REPORT ' "$log" || { echo "perf_bench: no report in $log" >&2; tail -20 "$log" >&2; return 1; }
	# A dead world (nobody fought) gives timings that read as a speedup: say so at once, per run (the table below
	# then exits 3 / INVALID, and --ab will not rank it).
	python3 -B "$self/gs_game_perf_bench_compare.py" --check "$log" | grep -a -E 'WARN|tree:' | sed 's/^/perf_bench: /' >&2 || true
	echo "$log"
}

if [[ $ab == 0 ]]; then
	log=$(run_one "$here" "${tag:-bench}" "$@")
	if [[ -n $ref ]]; then
		python3 "$self/gs_game_perf_bench_compare.py" "$ref" "$log"
	else
		echo "perf_bench: no reference profile (PERF_BENCH_REF / --ref): report only, in $log"
		grep -h '^PERF_BENCH_SIDECAR ' "$log" | cut -c1-600
		python3 "$self/gs_game_perf_bench_compare.py" --check "$log"
	fi
	exit 0
fi

runs=()
for ((i = 1; i <= n; i++)); do
	for side in A B; do
		spec=$dir_a
		[[ $side == B ]] && spec=$dir_b
		log=$(run_one "$spec" "$side" "$@") || { echo "perf_bench: $side run $i failed; no comparison" >&2; exit 1; }
		runs+=("$side=$log")
	done
done
aaf=()
[[ $aa == 1 ]] && aaf=(--aa)
python3 -B "$self/gs_game_perf_bench_compare.py" --ab "${aaf[@]}" "${runs[@]}"

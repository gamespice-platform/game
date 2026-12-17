#!/usr/bin/env bash
# The game contract of the Nightly Performance tab: arguments in, one perf report v1 (gs-profiler docs/perf-report.md) out.
# A game's tools/perf.sh is
#   export PERF_GAME=fc PERF_SERVER_SCENE=res://tools/x.tscn PERF_SERVER_BOTS_ARG='--n=%d' ...
#   exec bash "$(dirname "$0")/../addons/gs_game/tools/gs_game_perf.sh" "$@"
#
#   tools/perf.sh --platform native|web --role client|server [--bots N] [--map M] [--duration S] [--out report.json] [--box staging02] [-- extra args]
#   tools/perf.sh compare [--aa] [--allow-diff KEY,...] A=bench.log B=bench.log A=... B=...
#
# compare: the bench logs side by side (gs_game_perf_bench_compare.py --ab). It fails loudly (FINGERPRINT MISMATCH, exit 4) when
#   the runs did not bench the same world: different links, a missing link, another map loaded, a different env or box (--aa, an
#   A/A run: also a different commit or tree content); exit 3 when a run was inert. NOISY MOVERS flags sides that moved unequally.
#
# native client: the game's perf bench (tools/perf_bench.sh, a GSGamePerfBench) windowed on a GPU box through gpu.sh: Vulkan on the
#   NVIDIA card. The report's gpu string is checked and a software renderer (llvmpipe, swiftshader, empty) is refused (exit 4): a frame
#   time from it says nothing about a player's machine.
# native server: the game's headless dedicated-server scene (PERF_SERVER_SCENE; PERF_SERVER_BOTS_ARG and PERF_SERVER_MAP_ARG are printf
#   formats for the scene's own flags) under gs-profiler's gs_profiler_run.tscn on this box. Headless has no renderer, so the report is
#   the per-frame and per-system cost (the tick breakdown the scene reports through GSFrameCost), not a draw time.
# web: gs_game_perf_web.mjs on the game's PERF_WEB_URL, or the game's own PERF_WEB_CMD (writes a perf report v1 to $PERF_OUT), run through
#   gpu.sh cdp-run so Chrome has real WebGL on the GPU box; PERF_WEB_UP/PERF_WEB_DOWN start and stop the server and page host around it,
#   PERF_WEB_SERVE is the port tunnelled to the box. A game with none of them exits 3 ("web capture not wired"), never a fake report.
# The report carries "tree" (the client bench's PERF_BENCH_TREE: commit, links, content and env hashes) and "box_load" (gs_game_box_load.sh: loadavg before/after, godot/heavy procs, GPU %, binary, noisy flag) so runs on a
# busy box are not compared as if the box were idle; the client bench's own sample is used, server and web runs are sampled here.
# --functions: after the timing run, a SEPARATE run under godot -d (engine script profiler: client = the bench with -d --script-top N, server =
#   gs_profiler_run --profile-script-top N) whose rows are merged into the report as `functions` (gs_game_perf_functions.py: top-N GDScript
#   functions by self ms per frame, share, and a release-scaled estimate). The timing run is never profiled; -d slows scripts, so read shares.
#   PERF_FUNCTIONS_TOP (default 30) sets N; the top 5 print on stderr. A failed function run warns and keeps the timing report. Native only.
# Exit: 0 report written, 2 bad arguments, 3 not supported, 4 software renderer, 1 run failed. The report path is the last stdout line.
# Environment: PERF_GAME (game_id), PERF_BENCH (default tools/perf_bench.sh), PERF_TIMEOUT (default 900 s), PERF_WARMUP (default 8 s),
# PERF_BOX (default staging02), PERF_BENCH_ARGS (extra bench args), PERF_BUDGET_MS (server spike threshold, default 16.7).
set -euo pipefail

if [[ ${1:-} == compare ]]; then
	shift
	[[ $# -ge 2 ]] || { echo "perf: compare [--aa] [--allow-diff KEY,...] A=log B=log ..." >&2; exit 2; }
	rc=0
	python3 -B "$(dirname "$0")/gs_game_perf_bench_compare.py" --ab "$@" || rc=$?
	(( rc == 4 )) && echo "perf: compare: FINGERPRINT MISMATCH, the A/B is not valid" >&2
	exit "$rc"
fi

here=$(cd "${PERF_PROJECT:-$(dirname "$0")/../../..}" && pwd)
platform=native role=client bots=4 map="" duration=20 out="" box=${PERF_BOX:-staging02}
functions=0 fn_run=0 fn_top=${PERF_FUNCTIONS_TOP:-30}
while [[ $# -gt 0 ]]; do
	case $1 in
		--platform) platform=$2; shift 2 ;;
		--role) role=$2; shift 2 ;;
		--bots) bots=$2; shift 2 ;;
		--map) map=$2; shift 2 ;;
		--duration) duration=$2; shift 2 ;;
		--out) out=$2; shift 2 ;;
		--box) box=$2; shift 2 ;;
		--functions) functions=1; shift ;;
		--functions-run) fn_run=1; shift ;;
		--) shift; break ;;
		*) echo "perf: unknown option $1" >&2; exit 2 ;;
	esac
done
[[ $platform == native || $platform == web ]] || { echo "perf: --platform native|web" >&2; exit 2; }
[[ $role == client || $role == server ]] || { echo "perf: --role client|server" >&2; exit 2; }
[[ $bots =~ ^[0-9]+$ && $duration =~ ^[0-9]+$ ]] || { echo "perf: --bots and --duration are whole numbers" >&2; exit 2; }
game=${PERF_GAME:-$(basename "$here")}
warm=${PERF_WARMUP:-8}
tmo=${PERF_TIMEOUT:-900}
[[ $fn_top =~ ^[0-9]+$ ]] || { echo "perf: PERF_FUNCTIONS_TOP is a whole number" >&2; exit 2; }
[[ -n $out ]] || out="$here/.godot/perf-report-$game-$platform-$role.json"
mkdir -p "$(dirname "$out")"
# shellcheck source=gs_game_box_load.sh
. "$(dirname "$0")/gs_game_box_load.sh"
# shellcheck source=gs_game_perf_lock.sh
. "$(dirname "$0")/gs_game_perf_lock.sh"
perf_lock "$out" || { echo "perf: another run still holds $out after PERF_LOCK_WAIT=${PERF_LOCK_WAIT:-3600}s" >&2; exit 5; }
log="${out%.json}.log"
: > "$log"

# Write the PERF_REPORT_V1 line of $log to $out, stamping what this script knows and the report may lack.
extract() {
	python3 - "$log" "$out" "$game" "$platform" "$role" <<'PY'
import json, sys
log, out, game, platform, role = sys.argv[1:6]
rep = None
for line in open(log, errors="replace"):
    if line.startswith("PERF_REPORT_V1 "):
        rep = json.loads(line[len("PERF_REPORT_V1 "):])
if rep is None:
    sys.exit(1)
if not rep.get("game_id"):
    rep["game_id"] = game
rep["platform"] = platform
rep["role"] = role
json.dump(rep, open(out, "w"), indent=1)
PY
}

# The box the run loads: the GPU box for a client or web run, this machine for the headless server.
load_box=$box; [[ $platform == native && $role == server ]] && load_box=local
load_before=$(box_load_sample "$load_box")
# Records the after-sample unless the bench already logged one, then copies the log's PERF_BENCH_LOAD into report $1 as box_load.
stamp_load() {
	grep -q '^PERF_BENCH_LOAD ' "$log" || box_load_record "$log" "$load_before" "$(box_load_sample "$load_box")" "$load_box" \
		"$([[ $platform == web ]] && echo web || echo editor)"
	python3 -I - "$log" "$1" <<'PY'
import json, sys
rec = tree = None
for line in open(sys.argv[1], errors="replace"):
    if line.startswith("PERF_BENCH_LOAD "):
        rec = json.loads(line[len("PERF_BENCH_LOAD "):])
    elif line.startswith("PERF_BENCH_TREE "):
        tree = json.loads(line[len("PERF_BENCH_TREE "):])
rep = json.load(open(sys.argv[2]))
if rec:
    rep["box_load"] = rec
if tree:
    rep["tree"] = tree
if rec or tree:
    json.dump(rep, open(sys.argv[2], "w"), indent=1)
PY
}

case "$platform/$role" in
	native/client)
		bench=${PERF_BENCH:-$here/tools/perf_bench.sh}
		[[ -f $bench ]] || { echo "perf: no $bench" >&2; exit 3; }
		# shellcheck disable=SC2086
		fn_d=() fn_a=()
		[[ $fn_run == 1 ]] && { fn_d=(-d); fn_a=(--script-top "$fn_top"); }
		GPU_TIMEOUT=$tmo bash "$bench" --box "$box" --tag "perf-$game${fn_d:+-functions}" "${fn_d[@]}" -- ${map:+--map "$map"} --bots "$bots" --seconds "$duration" --warmup "$warm" "${fn_a[@]}" ${PERF_BENCH_ARGS:-} "$@" > "$log" 2>&1 || true
		# The bench prints its summary here and keeps the whole run (with the PERF_REPORT_V1 line) in a log of its own: "... -> <log>".
		benchlog=$(sed -n 's/^perf_bench: .* -> \(\/.*\.log\)$/\1/p' "$log" | head -1)
		[[ -n $benchlog && -f $benchlog ]] && cat "$benchlog" >> "$log"
		;;
	native/server)
		scene=${PERF_SERVER_SCENE:-}
		[[ -n $scene ]] || { echo "perf: $game has no PERF_SERVER_SCENE" >&2; exit 3; }
		sargs=()
		# shellcheck disable=SC2059
		# A format may hold several words ('--bots %d'): split them, so the scene sees two arguments.
		if [[ -n ${PERF_SERVER_BOTS_ARG:-} ]]; then read -ra w <<< "$(printf -- "$PERF_SERVER_BOTS_ARG" "$bots")"; sargs+=("${w[@]}"); fi
		# shellcheck disable=SC2059
		if [[ -n $map && -n ${PERF_SERVER_MAP_ARG:-} ]]; then read -ra w <<< "$(printf -- "$PERF_SERVER_MAP_ARG" "$map")"; sargs+=("${w[@]}"); fi
		# A fresh worktree has no .godot cache: the headless run then fails with 'GSPaths not declared' (class_name registry empty).
		# Import once first (client and web runs import through gpu.sh on the GPU box; this path runs on this machine).
		[[ -f $here/.godot/global_script_class_cache.cfg ]] || (cd "$here" && heavy -- timeout "$tmo" godot --headless --path . --import) > "$log.import" 2>&1 || true
		fn_d=() fn_a=()
		[[ $fn_run == 1 ]] && { fn_d=(-d); fn_a=(--profile-script-top "$fn_top"); }
		(cd "$here" && heavy -- timeout "$tmo" godot --headless "${fn_d[@]}" --path . res://addons/gs_profiler/tools/gs_profiler_run.tscn -- \
			--profile-scene "$scene" --profile-warmup "$warm" --profile-seconds "$duration" --profile-budget "${PERF_BUDGET_MS:-16.7}" \
			--profile-game "$game" --profile-map "$map" --profile-bots "$bots" --profile-role server "${fn_a[@]}" "${sargs[@]}" "$@") > "$log" 2>&1 || true
		;;
	web/*)
		# PERF_WEB_URL: the page of a game whose server is already up (or that PERF_WEB_UP starts); gs_game_perf_web.mjs measures it.
		# PERF_WEB_CMD: a game's own capture instead (writes a perf report v1 to $PERF_OUT). PERF_WEB_UP / PERF_WEB_DOWN bring the server
		# and the page's host up and down around it; PERF_WEB_SERVE is the local port cdp-run tunnels to the box's Chrome.
		webcmd=${PERF_WEB_CMD:-}
		if [[ -z $webcmd && -n ${PERF_WEB_URL:-} ]]; then
			webcmd="node '$(dirname "$0")/gs_game_perf_web.mjs' --url \"\$PERF_WEB_URL\" --game '$game' --out \"\$PERF_OUT\" --duration \"\$PERF_DURATION\" --warmup $warm --bots \"\$PERF_BOTS\" --map \"\$PERF_MAP\" --role \"\$PERF_ROLE\" --commit '$(git -C "$here" rev-parse HEAD 2>/dev/null || true)'"
		fi
		[[ -n $webcmd ]] || { echo "perf: web capture is not wired for $game (set PERF_WEB_URL or PERF_WEB_CMD)" >&2; exit 3; }
		export PERF_OUT=$out PERF_BOTS=$bots PERF_MAP=$map PERF_DURATION=$duration PERF_ROLE=$role
		[[ -z ${PERF_WEB_UP:-} ]] || (cd "$here" && bash -c "$PERF_WEB_UP") > "$log" 2>&1 || { echo "perf: PERF_WEB_UP failed" >&2; tail -10 "$log" >&2; exit 1; }
		serve=(); [[ -z ${PERF_WEB_SERVE:-} ]] || serve=(--serve "$PERF_WEB_SERVE")
		"${NATIVES_PIN_SH:-$(dirname "${GPU_SH:-/home/gamedev/godot/gs-bootstrap/tools/gpu.sh}")/natives_pin.sh}" --link "$here" || { echo "perf: refusing $here: a native library is not the pinned one (exit 6)" >&2; exit 6; }
		GPU_TIMEOUT=$tmo GPU_BOX=$box bash "${GPU_SH:-/home/gamedev/godot/gs-bootstrap/tools/gpu.sh}" cdp-run "${serve[@]}" -- bash -c "$webcmd" >> "$log" 2>&1; wrc=$?
		[[ -z ${PERF_WEB_DOWN:-} ]] || (cd "$here" && bash -c "$PERF_WEB_DOWN") >> "$log" 2>&1 || true
		[[ -s $out ]] && { stamp_load "$out"; echo "$out"; exit 0; }
		(( wrc == 4 )) && { echo "perf: refusing a software renderer in the web capture" >&2; exit 4; }
		echo "perf: web capture wrote no report (exit $wrc)" >&2; tail -15 "$log" >&2; exit 1
		;;
esac

extract || { echo "perf: no PERF_REPORT_V1 in $log" >&2; tail -15 "$log" >&2; exit 1; }
stamp_load "$out"
if [[ $platform == native && $role == client ]]; then
	gpu=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("gpu",""))' "$out")
	if [[ -z $gpu ]] || echo "$gpu" | grep -qiE 'llvmpipe|swiftshader|software|softpipe'; then
		echo "perf: refusing a software renderer ('$gpu'); a real GPU box is required" >&2
		rm -f -- "$out"
		exit 4
	fi
	echo "perf: gpu=$gpu" >&2
fi
if [[ $functions == 1 && $fn_run == 0 ]]; then
	if [[ $platform == web ]]; then
		echo "perf: --functions is native only (the web build has no script debugger); skipped" >&2
	else
		# A separate run (this script again, -d): the timing run above stays un-profiled. Its failure keeps the timing report.
		fn_out="${out%.json}.functions.json"
		rm -f -- "$fn_out"
		fn_args=(--platform "$platform" --role "$role" --bots "$bots" --duration "$duration" --box "$box" --out "$fn_out" --functions-run)
		[[ -z $map ]] || fn_args+=(--map "$map")
		[[ $# -eq 0 ]] || fn_args+=(-- "$@")
		bash "$0" "${fn_args[@]}" > /dev/null && python3 -I "$(dirname "$0")/gs_game_perf_functions.py" "$out" "$fn_out" --top "$fn_top" \
			|| echo "perf: function run failed; the report has no functions section" >&2
	fi
fi
echo "$out"

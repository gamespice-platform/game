#!/usr/bin/env bash
# gs_game_frozen_bench.sh --ingest: off by default (no converter or nightly call), on it converts the FROZEN_BENCH result with
# frozen_bench_to_perf.py and runs `nightly perf ingest - --game G --role server` (report on stdin); a missing converter is refused before any
# run (exit 2), a failing ingest exits 7. Everything outside the script is faked (gpu.sh, natives pin, converter, nightly; box
# "local"), so no GPU box, Godot or ledger is touched.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
bench=$here/addons/gs_game/tools/gs_game_frozen_bench.sh
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
check() { if eval "$2"; then echo "  ok    $1"; else echo "  FAIL  $1"; fail=1; fi; }

mkdir -p "$tmp/co" "$tmp/logs"
git -C "$tmp/co" init -q && git -C "$tmp/co" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
printf 'tg quick repo 1 2 7 res://x.tscn --bots 2\n' > "$tmp/presets"
cat > "$tmp/gpu.sh" <<'G'
#!/usr/bin/env bash
echo 'TICK_PROBE {"ticks": 100, "tick_hz": 60.0, "tick_ms": {"p50": 2.0, "p95": 3.0, "p99": 4.0, "mean": 2.1, "max": 9.0}, "script_ms": {"p50": 1.5}, "cpu_ms_per_tick": 5.0, "rss_mb": 300.0, "rss_peak_mb": 310.0}'
G
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/pin.sh"
cat > "$tmp/conv.py" <<'G'
import sys
a = sys.argv[1:]
open(sys.argv[0] + ".called", "w").write(" ".join(a[1:]) + "\n")
src = open(a[0]).read()
assert "FROZEN_BENCH {" in src, "converter input has no FROZEN_BENCH line"
open(a[a.index("--out") + 1], "w").write('{"game_id": "tg"}\n')
G
cat > "$tmp/nightly" <<'G'
#!/usr/bin/env bash
echo "$*" > "$NIGHTLY_CALLS"
cat > "$NIGHTLY_CALLS.stdin"
[[ -z ${NIGHTLY_FAIL:-} ]]
G
chmod +x "$tmp/gpu.sh" "$tmp/pin.sh" "$tmp/nightly"
export FROZEN_BENCH_MAX_LOAD=100000  # the runs are fake, the load of this machine is not under test
export FROZEN_BENCH_PRESETS=$tmp/presets GPU_SH=$tmp/gpu.sh NATIVES_PIN_SH=$tmp/pin.sh FROZEN_BENCH_LOGS=$tmp/logs
export FROZEN_BENCH_CONVERTER=$tmp/conv.py FROZEN_BENCH_NIGHTLY=$tmp/nightly NIGHTLY_CALLS=$tmp/calls
run() { bash "$bench" tg quick -n 1 --box local --dir "$tmp/co" --label L "$@" > "$tmp/out" 2> "$tmp/err"; }

run; rc=$?
check "off by default: the run passes (rc $rc)" "[ $rc -eq 0 ]"
check "off by default: prints FROZEN_BENCH" "grep -q '^FROZEN_BENCH ' '$tmp/out'"
check "off by default: no nightly call, no report" "[ ! -e '$tmp/calls' ] && ! ls '$tmp'/logs/*.perf.json >/dev/null 2>&1"

run --ingest; rc=$?
check "--ingest: the run passes (rc $rc)" "[ $rc -eq 0 ]"
rep=$(ls "$tmp"/logs/*-tg-quick-L.perf.json 2>/dev/null | head -1)
check "--ingest: the report is saved beside the logs" "[ -n '$rep' ]"
check "--ingest: the converter gets role server and the game id" "grep -q -- '--game-id tg --role server' '$tmp/conv.py.called'"
check "--ingest: nightly perf ingest reads the report on stdin (the CLI cannot open files)" "[ \"\$(cat '$tmp/calls')\" = \"perf ingest - --game tg --role server --platform native --label L\" ] && grep -q tg '$tmp/calls.stdin'"

rm -f "$tmp/calls"; FROZEN_BENCH_INGEST=1 run; rc=$?
check "FROZEN_BENCH_INGEST=1 ingests too (rc $rc)" "[ $rc -eq 0 ] && [ -e '$tmp/calls' ]"

NIGHTLY_FAIL=1 run --ingest; rc=$?
check "a failing ingest exits 7 after the result line (rc $rc)" "[ $rc -eq 7 ] && grep -q '^FROZEN_BENCH ' '$tmp/out'"

rm -f "$tmp/calls"; FROZEN_BENCH_CONVERTER=$tmp/none.py run --ingest; rc=$?
check "a missing converter exits 2 before any run (rc $rc)" "[ $rc -eq 2 ] && [ ! -e '$tmp/calls' ] && ! grep -q 'run 1/1' '$tmp/err'"
exit $fail

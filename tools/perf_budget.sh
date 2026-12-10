#!/usr/bin/env bash
# Frame-time, memory and load budget per map, measured on the family's GPU box (the GTX 1660 Ti laptop by default).
#   tools/perf_budget.sh [--maps a,b,c] [--runs 3] [--seconds 20] [--tolerance 0.10] [--out FILE]
#                        [--update] [--post] [--from-runs DIR] [--present xvfb|xorg] [--wall SECONDS]
# The shared script (gs-game/tools); a game's tools/perf_budget.sh cds to its root and execs it, and tools/qa.conf says
# what to run: PERF_CASES (default cases), perf_run_case CASE SECONDS (prints one `PERF {json}` line with p50_ms, p95_ms,
# p99_ms, stall_ms, load_s, rss_mb, gpu, resolution plus the game's own metrics), PERF_METRICS ("name:slack:cap ..."),
# PERF_PACK_DIRS ("dir/{case} ...", summed into pack_mb, optional), perf_prepare (optional, the GPU box's import).
# A PERF line that also carries texture_mb, buffer_mb and video_mb (GSGameGpuMem.merge_into) has their medians printed and stored
# under each map's "info" in the result; they are never budgeted.
# Each case is run RUNS times; the median of each metric is compared with tests/perf_budget.json: a metric fails past baseline * (1 + tolerance)
# (and its slack) or past its absolute cap. --update records the medians as the new baseline. A baseline taken on another
# GPU is refused (exit 3), never compared. --post sends the result to the nightly panel's /qa page (kind perf) through dev01.
# The result carries "box_load" (addons/gs_game/tools/gs_game_box_load.sh: loadavg, godot/heavy procs and GPU % on the box, sampled
# before the import and after the last case, plus the binary and a noisy flag when load1 > cores/2); the summary prints it.
# The box is GPU_BOX (default staging, gpu.sh's own default).
# --present (or PERF_PRESENT) picks how the window is presented: xvfb (default, gpu.sh's Xvfb: every frame is an XPutImage copy,
# which dominates a client's p50, 5 ms vs 16 ms on FC dm_pit) or xorg (GPU_XORG=1, a headless Xorg on the card, the real present path).
# Each mode has its own baseline: xvfb in tests/perf_budget.json "maps" (unchanged), xorg under "present": {"xorg": {gpu, recorded,
# commit, maps}}. The caps, slack and tolerance are shared by both and --update never touches them: a cap is never raised to fit a mode.
# Exit 0 pass, 1 regression, 2 a run failed, 3 GPU mismatch, 75 skipped. Result JSON: --out, default .godot/perf/<timestamp>.json.
# A case that prints no PERF line (the GPU box stayed busy past gpu.sh's GPU_TIMEOUT, the usual cause, not a defect of the map)
# is retried PERF_RETRIES times (default 2, 0 = no retry), PERF_RETRY_WAIT seconds apart (default 600). Still nothing: it is
# reported as "perf: SKIPPED <case>" (never FAILED), left out of the comparison and named in the result's "skipped" list; with
# nothing else failing the exit is 75 (skipped), so a run that measured nothing never reads as a pass. The import is retried
# the same way. --wall SECONDS (or PERF_WALL_S; 0 = unlimited) is the wall-clock budget of the whole script: unset, it is derived from
# HEAVY_JOB_MAX_MIN (the heavy queue's kill time) minus PERF_WALL_MARGIN_S (default 600), and unlimited when that is unset too. Before each
# map the time left is shared out over the maps still to do: a map gets fewer runs (at least 1, never more than --runs) when the full
# count would not fit, and a map that cannot fit even one run is reported "perf: SKIPPED <case>" (wall budget) and named in "skipped",
# so the job ends 0/1/75 instead of being killed (exit 124). Budgets, tolerances and caps are never touched. Callers (the nightly job scripts) just call this; they keep no retry loop of their own.
set -uo pipefail
ROOT=$PWD
GAME=$(basename "$ROOT")
[ -f tools/qa.conf ] || { echo "perf: no tools/qa.conf in $ROOT" >&2; exit 2; }
# shellcheck disable=SC1091
. tools/qa.conf
retries=${PERF_RETRIES:-2}; retry_wait=${PERF_RETRY_WAIT:-600}; skipped=()
present=${PERF_PRESENT:-xvfb}
start_s=$SECONDS; wall=${PERF_WALL_S:-}
if [ -z "$wall" ]; then
    if [ "${HEAVY_JOB_MAX_MIN:-0}" -gt 0 ] 2>/dev/null; then
        wall=$((HEAVY_JOB_MAX_MIN * 60 - ${PERF_WALL_MARGIN_S:-600})); [ "$wall" -gt 0 ] || wall=1
    else wall=0; fi
fi
maps=${PERF_CASES:?tools/qa.conf must set PERF_CASES}; runs=3; seconds=${PERF_SECONDS:-20}; tol=""; out=""; update=0; post=0; from=""
while [ $# -gt 0 ]; do
    case "$1" in
        --maps) maps=$2; shift 2 ;;
        --runs) runs=$2; shift 2 ;;
        --seconds) seconds=$2; shift 2 ;;
        --tolerance) tol=$2; shift 2 ;;
        --out) out=$2; shift 2 ;;
        --update) update=1; shift ;;
        --post) post=1; shift ;;
        --from-runs) from=$2; shift 2 ;;
        --present) present=$2; shift 2 ;;
        --wall) wall=$2; shift 2 ;;
        -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown argument $1" >&2; exit 2 ;;
    esac
done
case "$present" in
    xvfb) unset GPU_XORG ;;
    xorg) export GPU_XORG=1 ;;
    *) echo "perf: --present is xvfb or xorg, not '$present'" >&2; exit 2 ;;
esac
stamp=$(date +%Y%m%d-%H%M%S)
work=${from:-.godot/perf/$stamp.runs}
out=${out:-.godot/perf/$stamp.json}
mkdir -p "$work" "$(dirname "$out")"
# shellcheck source=../addons/gs_game/tools/gs_game_box_load.sh
. "$(dirname "$(readlink -f "$0")")/../addons/gs_game/tools/gs_game_box_load.sh"
load_box=${GPU_BOX:-staging}

# perf_retry WHAT CMD...: runs CMD until it succeeds, retrying (waiting between) up to $retries times; CMD's last status when it gives up.
perf_retry() {
    local what=$1 n=0 rc; shift
    while :; do
        "$@"; rc=$?
        [ "$rc" -eq 0 ] && return 0
        [ "$n" -lt "$retries" ] || return "$rc"
        n=$((n + 1)); echo "perf: $what failed (usually a busy GPU box); retry $n/$retries in ${retry_wait}s" >&2
        sleep "$retry_wait"
    done
}
# The caps below are on the whole gpu.sh call, which also covers the upload and the wait for the box's lock; the run itself is
# capped on the box by GPU_TIMEOUT, which only starts once the lock is held. PERF_QUEUE_S (default 1 h) is that wait's allowance, and
# qa.conf's perf_run_case adds it to its per-case cap the same way. The import is 900 s on a cold box (twice over a stale class
# cache), so PERF_IMPORT_S (default 45 min, the heavy cap) leaves room for that plus the upload.
PERF_QUEUE_S=${PERF_QUEUE_S:-3600}; PERF_IMPORT_S=${PERF_IMPORT_S:-2700}
perf_import_default() { GPU_TIMEOUT=1800 timeout -k 10 $((PERF_IMPORT_S + PERF_QUEUE_S)) ../gpu.sh run "$GAME" --headless --import >"$work/import.log" 2>&1; }
perf_import_custom() { perf_prepare >"$work/import.log" 2>&1; }
perf_one() { perf_run_case "$1" "$2" >"$work/$1.$3.log" 2>&1; grep -m1 '^PERF ' "$work/$1.$3.log" | cut -c6- >"$work/$1.$3.json"; [ -s "$work/$1.$3.json" ]; }

if [ -z "$from" ]; then
    rm -f "$work/box_load.log"; load_before=$(box_load_sample "$load_box")
    # The box keeps its own class cache; a stale one fails every script with "not declared".
    if declare -F perf_prepare >/dev/null; then imp=perf_import_custom; else imp=perf_import_default; fi
    perf_retry "the import" "$imp" || { echo "perf: import on the GPU box failed after $retries retries, see $work/import.log" >&2; exit 2; }
    kept=(); read -ra todo <<<"${maps//,/ }"; ndone=0; nruns=0; runs_s=0
    [ "$wall" -gt 0 ] && echo "perf: wall budget ${wall}s ($((SECONDS - start_s))s used by the import)"
    for m in "${todo[@]}"; do
        got=1; want=$runs
        if [ "$wall" -gt 0 ]; then
            left=$((wall - (SECONDS - start_s))); est=$((nruns > 0 ? runs_s / nruns : 0))
            if [ "$est" -gt 0 ]; then
                want=$((left / (${#todo[@]} - ndone) / est)); [ "$want" -gt "$runs" ] && want=$runs
                if [ "$left" -lt "$est" ]; then want=0; elif [ "$want" -lt 1 ]; then want=1; fi
            elif [ "$left" -le 0 ]; then want=0; fi
            if [ "$want" -lt 1 ]; then
                echo "perf: SKIPPED $m: wall budget ${wall}s used up (${left}s left, a run takes ~${est}s), not a regression" >&2
                skipped+=("$m"); ndone=$((ndone + 1)); continue
            fi
            [ "$want" -lt "$runs" ] && echo "perf: $m gets $want of $runs runs to fit the wall budget (${left}s left, ~${est}s a run)" >&2
        fi
        for ((i = 1; i <= want; i++)); do
            t0=$SECONDS
            echo "perf: $m run $i/$want"
            if ! perf_retry "$m run $i" perf_one "$m" "$seconds" "$i"; then
                echo "perf: SKIPPED $m: run $i printed no PERF line after $retries retries (infrastructure, see $work/$m.$i.log), not a regression" >&2
                skipped+=("$m"); got=0; break
            fi
            nruns=$((nruns + 1)); runs_s=$((runs_s + SECONDS - t0))
        done
        ndone=$((ndone + 1))
        [ "$got" = 1 ] && kept+=("$m")
        # A case that wrote ".godot/perf_media/<case>.seq" (client_bench --seq) on the box has its frames fetched for the post's clip.
        [ "$got" = 1 ] && { ../gpu.sh pull "$GAME" ".godot/perf_media/$m.seq" "${out%.json}.media" >/dev/null 2>&1 || true; }
    done
    [ ${#kept[@]} -gt 0 ] || { echo "perf: SKIPPED every case (no PERF line after $retries retries): ${skipped[*]}" >&2; exit 75; }
    maps=$(IFS=,; echo "${kept[*]}")
    box_load_record "$work/box_load.log" "$load_before" "$(box_load_sample "$load_box")" "$load_box" release
fi

commit=$(git rev-parse HEAD 2>/dev/null || true)
dirty=$([ -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ] && echo 1 || echo 0)
PERF_METRICS="${PERF_METRICS:-p50_ms:0.5:25 p95_ms:2:33.3 p99_ms:2:40 stall_ms:10:120 load_s:1:20 rss_mb:50:3000 pack_mb:0.2:100}" \
PERF_PACK_DIRS="${PERF_PACK_DIRS:-}" PERF_GAME="$GAME" PERF_PRESENT="$present" PERF_SKIPPED="${skipped[*]:-}" \
python3 -I - "$work" "$out" "$maps" "$update" "$tol" "$commit" "$dirty" <<'PY'
import glob, json, os, statistics, subprocess, sys, time
work, out, maps, update, tol, commit, dirty = sys.argv[1:8]
update = update == "1"
BASE = "tests/perf_budget.json"
os.makedirs("tests", exist_ok=True)
# metric: (absolute slack under which a change never counts, default cap); lower is better for all of them.
METRICS = {k: (float(sl), float(cap)) for k, sl, cap in (x.split(":") for x in os.environ["PERF_METRICS"].split())}
PACK_DIRS = os.environ["PERF_PACK_DIRS"].split()
INFO = ("texture_mb", "buffer_mb", "video_mb")

def pack_mb(m):
    total = 0
    for root in (d.replace("{case}", m) for d in PACK_DIRS):
        if os.path.isfile(root):
            total += os.path.getsize(root)
        for d, _, fs in os.walk(root):
            total += sum(os.path.getsize(os.path.join(d, f)) for f in fs)
    return total / 1048576.0

PRESENT = os.environ["PERF_PRESENT"]
full = json.load(open(BASE)) if os.path.exists(BASE) else {}
# xvfb is the file's own top level; any other mode keeps gpu/recorded/commit/maps under "present"; caps, slack, tolerance are shared.
if PRESENT == "xvfb":
    base = full
else:
    base = {k: full[k] for k in ("tolerance", "caps", "slack") if k in full}
    base.update(full.get("present", {}).get(PRESENT, {}))
tolerance = float(tol) if tol else float(base.get("tolerance", 0.10))
result = {"game": os.environ["PERF_GAME"], "present": PRESENT, "time": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "commit": commit, "dirty": dirty == "1",
          "tolerance": tolerance, "maps": {}, "failures": [], "skipped": os.environ["PERF_SKIPPED"].split()}
gpus = set()
for m in maps.split(","):
    runs = [json.load(open(f)) for f in sorted(glob.glob(f"{work}/{m}.*.json"))]
    if not runs:
        sys.exit(f"perf: no runs for {m} in {work}")
    gpus |= {r["gpu"] for r in runs}
    med, noise = {}, {}
    # Info metrics (GSGameGpuMem: texture_mb, buffer_mb, video_mb): the median is reported when the runs carry it, never compared.
    info = {k: statistics.median([r[k] for r in runs]) for k in INFO if all(k in r for r in runs)}
    for k in METRICS:
        if k == "pack_mb":
            med[k], noise[k] = pack_mb(m), 0.0
            continue
        vals = [r[k] for r in runs]
        med[k] = statistics.median(vals)
        noise[k] = (max(vals) - min(vals)) / med[k] * 100.0 if med[k] else 0.0
    result["maps"][m] = {"median": med, "noise_pct": noise, "info": {k: round(v, 1) for k, v in info.items()}, "runs": runs}
if len(gpus) != 1:
    sys.exit(f"perf: the runs span several GPUs: {sorted(gpus)}")
result["gpu"] = gpus.pop()
# The load sample of the box (--from-runs reuses the one the runs' directory holds; none = an older directory).
result["box_load"] = None
if os.path.exists(f"{work}/box_load.log"):
    for line in open(f"{work}/box_load.log"):
        if line.startswith("PERF_BENCH_LOAD "):
            result["box_load"] = json.loads(line[len("PERF_BENCH_LOAD "):])
result["resolution"] = next(iter(result["maps"].values()))["runs"][0].get("resolution", "")

caps = dict(base.get("caps", {}))
slack = dict(base.get("slack", {}))
for k, (s, c) in METRICS.items():
    caps.setdefault(k, c); slack.setdefault(k, s)
if update:
    new = {"gpu": result["gpu"], "resolution": result["resolution"], "recorded": result["time"], "commit": commit,
           "maps": dict(base.get("maps", {}))}
    if base.get("gpu") not in (None, result["gpu"]):
        new["maps"] = {}
    for m, r in result["maps"].items():
        new["maps"][m] = {k: round(v, 3) for k, v in r["median"].items()}
    if PRESENT == "xvfb":
        full.update({"tolerance": tolerance, "caps": caps, "slack": slack}); full.update(new)
    else:  # only this mode's block changes; the file's top level (the xvfb baseline, caps) stays as it was
        for k, v in (("tolerance", tolerance), ("caps", caps), ("slack", slack)):
            full.setdefault(k, v)
        full.setdefault("present", {})[PRESENT] = new
    json.dump(full, open(BASE, "w"), indent=2); open(BASE, "a").write("\n")
    result["updated_baseline"] = True
    base = {**{k: full[k] for k in ("tolerance", "caps", "slack")}, **new}
mismatch = bool(base) and base.get("gpu") != result["gpu"]
result["gpu_mismatch"] = mismatch
result["baseline_gpu"] = base.get("gpu", "")
checks = 0
for m, r in result["maps"].items():
    b = base.get("maps", {}).get(m)
    r["metrics"] = {}
    for k, v in r["median"].items():
        row = {"value": round(v, 3), "cap": caps[k], "noise_pct": round(r["noise_pct"][k], 1)}
        if b and not mismatch and k in b:
            row["baseline"] = b[k]
            row["budget"] = round(min(caps[k], max(b[k] * (1 + tolerance), b[k] + slack[k])), 3)
        else:
            row["budget"] = caps[k]
        checks += 1
        why = []
        if v > caps[k]:
            why.append(f"over the cap {caps[k]}")
        if "baseline" in row and v > max(b[k] * (1 + tolerance), b[k] + slack[k]):
            why.append(f"{(v / b[k] - 1) * 100:+.0f}% vs baseline {b[k]}")
        row["status"] = "fail" if why else "ok"
        if why:
            result["failures"].append({"name": f"{m} {k} {v:.2f}", "reasons": why})
        r["metrics"][k] = row
    del r["noise_pct"]
result["total"] = checks
result["ok"] = not result["failures"] and not mismatch
json.dump(result, open(out, "w"), indent=2); open(out, "a").write("\n")

print(f"perf: {result['gpu']} {result['resolution']} present {PRESENT}, median of {len(next(iter(result['maps'].values()))['runs'])}, tolerance {tolerance:.0%}")
print(f"  {'map':<14}" + "".join(f"{k:>10}" for k in METRICS))
for m, r in result["maps"].items():
    print(f"  {m:<14}" + "".join(f"{r['metrics'][k]['value']:>10.2f}" for k in METRICS))
    print(f"  {'  noise %':<14}" + "".join(f"{r['metrics'][k]['noise_pct']:>10.1f}" for k in METRICS))
for m, r in result["maps"].items():
    if r["info"]:
        print(f"  {m:<14}" + "  (GPU memory, not budgeted) " + "  ".join(f"{k} {v:.1f}" for k, v in r["info"].items()))
bl = result["box_load"]
if bl:
    one = lambda x: "unknown" if not isinstance(x, dict) else f"{x['load1']:.2f}"
    ref = next((x for x in (bl["after"], bl["before"]) if isinstance(x, dict)), None)
    print(f"  box load ({bl['box']}): load1 {one(bl['before'])} -> {one(bl['after'])}" + (f" of {ref['cores']} cores, godot procs {ref['godot_procs']}, gpu {ref['gpu_util']}%" if ref else "")
          + f", binary {bl['binary']}" + ("  NOISY (load1 > cores/2: timings suspect)" if bl["noisy"] else ""))
for f in result["failures"]:
    print("  FAIL", f["name"], "-", "; ".join(f["reasons"]))
if mismatch:
    print(f"perf: baseline was taken on '{base.get('gpu')}', this is '{result['gpu']}': not compared (use --update to rebase)")
print(f"perf: {'updated ' + BASE if update else 'result ' + out} | {'ok' if result['ok'] else 'FAILED'}")
if result["skipped"]:
    print("perf: SKIPPED (infrastructure, not compared): " + " ".join(result["skipped"]))
sys.exit(3 if mismatch else (1 if not result["ok"] else (75 if result["skipped"] else 0)))
PY
rc=$?
if [ "$post" = 1 ] && [ -s "$out" ]; then
    # The payload is the result plus the /api/qa summary; qa-post.sh lives with the panel on dev01.
    # Any "<name>.seq" frame dirs a case left in "<out>.media" go up as mp4 clips beside the numbers.
    vid=$(mktemp -d); "$(dirname "$0")/seq_to_mp4.sh" "${out%.json}.media" "$vid"
    python3 -I - "$out" "$vid" <<'PY' | ssh dev01 "f=\$(mktemp) && cat >\$f && QA_COMMIT=$commit ~/stack/nightly/scripts/qa-post.sh perf $GAME \$f; r=\$?; rm -f \$f; exit \$r"
import base64, glob, json, os, sys
r = json.load(open(sys.argv[1]))
clips = [{"name": os.path.basename(f), "data": base64.b64encode(open(f, "rb").read()).decode()} for f in sorted(glob.glob(sys.argv[2] + "/*.mp4"))]
metrics = {m: {k: {x: v[x] for x in ("value", "baseline", "budget", "cap", "noise_pct", "status") if x in v} for k, v in d["metrics"].items()} for m, d in r["maps"].items()}
print(json.dumps({"ok": r["ok"], "timestamp": r["time"], "failures": r["failures"] + ([{"name": "GPU mismatch", "reasons": [f"baseline on {r['baseline_gpu']}, run on {r['gpu']}"]}] if r["gpu_mismatch"] else []),
    "summary": {"total": r["total"], "failed": len(r["failures"]) + int(r["gpu_mismatch"]), "gpu": r["gpu"], "tolerance": r["tolerance"],
                "resolution": r["resolution"], "present": r.get("present", "xvfb"), "dirty": r["dirty"], "metrics": metrics, "box_load": r.get("box_load")}, "attachments": clips}))
PY
fi
exit $rc

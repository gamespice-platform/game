#!/usr/bin/env bash
# tools/perf_budget.sh with saved runs (--from-runs): GPU memory keys (texture_mb, buffer_mb, video_mb) are reported as the median
# under each map's "info" and never fail the budget; runs without them still pass and have no info.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
check() { if eval "$2"; then echo "  ok    $1"; else echo "  FAIL  $1"; fail=1; fi; }
mkdir -p "$tmp/game/tools" "$tmp/game/tests" "$tmp/runs"
echo 'PERF_CASES=m1' >"$tmp/game/tools/qa.conf"
run() { # file texture video
    python3 -I - "$1" "$2" "$3" <<'PY'
import json, sys
d = {"p50_ms": 6.5, "p95_ms": 10, "p99_ms": 12, "stall_ms": 80, "load_s": 5, "rss_mb": 1000, "gpu": "T", "resolution": "1x1"}
if sys.argv[2] != "-":
    d.update(texture_mb=float(sys.argv[2]), buffer_mb=10.0, video_mb=float(sys.argv[3]))
json.dump(d, open(sys.argv[1], "w"))
PY
}
cd "$tmp/game" || exit 2
run "$tmp/runs/m1.1.json" 500 600; run "$tmp/runs/m1.2.json" 520 640; run "$tmp/runs/m1.3.json" 510 620
out=$("$here/tools/perf_budget.sh" --from-runs "$tmp/runs" --out "$tmp/a.json" 2>&1); rc=$?
check "runs with GPU memory pass (rc $rc)" "[ $rc -eq 0 ]"
check "the table prints the texture median" "echo '$out' | grep -q 'texture_mb 510.0'"
check "the result holds the medians under info" "python3 -I -c \"import json,sys; i=json.load(open('$tmp/a.json'))['maps']['m1']['info']; sys.exit(0 if i=={'texture_mb':510.0,'buffer_mb':10.0,'video_mb':620.0} else 1)\""
check "GPU memory is not a budgeted metric" "! python3 -I -c \"import json,sys; sys.exit(0 if 'texture_mb' in json.load(open('$tmp/a.json'))['maps']['m1']['metrics'] else 1)\""
rm -f "$tmp"/runs/*; for i in 1 2 3; do run "$tmp/runs/m1.$i.json" - -; done
out=$("$here/tools/perf_budget.sh" --from-runs "$tmp/runs" --out "$tmp/b.json" 2>&1); rc=$?
check "runs without GPU memory still pass (rc $rc)" "[ $rc -eq 0 ]"
check "and have an empty info" "python3 -I -c \"import json,sys; sys.exit(0 if json.load(open('$tmp/b.json'))['maps']['m1']['info']=={} else 1)\""
exit $fail

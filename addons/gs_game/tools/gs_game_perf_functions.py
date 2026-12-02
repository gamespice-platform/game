#!/usr/bin/env python3
"""Merges a -d function run into a perf report v1 as its `functions` section (gs_game_perf.sh --functions).

usage: gs_game_perf_functions.py NORMAL_REPORT.json FUNCTIONS_REPORT.json [--top N]

NORMAL_REPORT is the un-profiled timing run and keeps every number it had. FUNCTIONS_REPORT is the separate `-d` run whose
script.top_functions (GSProfilerPerfReport) holds the engine script profiler's rows. The engine's script profiler slows scripts
and only exists in the editor binary, so each row also carries `release_ms_per_frame`: self ms scaled by the ratio of the two
runs' average frame time (normal / debug), and `share_pct` of the profiled script time. The result is written back to NORMAL_REPORT.
Prints the top rows. Exit 0 merged, 1 the function run has no function rows.
"""
import json
import sys


def merge(normal: dict, fn: dict, top: int) -> dict:
    rows = (fn.get("script") or {}).get("top_functions") or []
    if not rows:
        raise ValueError("the function run has no script.top_functions (not started with -d, or no script ran)")
    n_ms = float(((normal.get("frame") or {}).get("ms") or {}).get("avg", 0.0))
    d_ms = float(((fn.get("frame") or {}).get("ms") or {}).get("avg", 0.0))
    scale = n_ms / d_ms if n_ms > 0 and d_ms > 0 else 1.0
    total = sum(float(r.get("self_ms_per_frame", 0.0)) for r in rows) or 1.0
    out = []
    for r in rows[:top] if top > 0 else rows:
        self_ms = float(r.get("self_ms_per_frame", 0.0))
        out.append({
            "name": r.get("name", ""), "path": r.get("path", ""),
            "self_ms_per_frame": self_ms, "total_ms_per_frame": float(r.get("total_ms_per_frame", 0.0)),
            "calls_per_frame": float(r.get("calls_per_frame", 0.0)), "us_per_call": float(r.get("us_per_call", 0.0)),
            "release_ms_per_frame": self_ms * scale, "share_pct": self_ms / total * 100.0,
        })
    normal["functions"] = {
        "source": "separate -d run (engine script profiler)", "top": out, "release_scale": scale,
        "frame_ms_debug": d_ms, "frame_ms_normal": n_ms,
        "note": "Rows come from a separate run under -d (GDScript profiler on, editor binary), never the timing run. self_ms_per_frame is "
                "inflated by the profiler; release_ms_per_frame is it times the normal/-d average frame ratio (%.2f), an estimate. "
                "Read shares first." % scale,
        "box_load": fn.get("box_load"),
    }
    return normal


def main(argv: list) -> int:
    args = [a for a in argv[1:]]
    top = 30
    if "--top" in args:
        i = args.index("--top")
        top = int(args[i + 1])
        del args[i:i + 2]
    if len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    normal = json.load(open(args[0]))
    fn = json.load(open(args[1]))
    try:
        merge(normal, fn, top)
    except ValueError as e:
        print("perf: %s" % e, file=sys.stderr)
        return 1
    json.dump(normal, open(args[0], "w"), indent=1)
    f = normal["functions"]
    print("perf: top functions (self ms/frame under -d; release-scaled x%.2f):" % f["release_scale"], file=sys.stderr)
    for r in f["top"][:5]:
        print("perf:   %-34s %7.3f ms  (~%.3f release)  %5.1f%%  %s" % (
            r["name"], r["self_ms_per_frame"], r["release_ms_per_frame"], r["share_pct"], r["path"]), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

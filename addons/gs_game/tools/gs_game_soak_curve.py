#!/usr/bin/env python3
"""A soak's curve: the server tick cost per time window, from a bench log, and a flat-or-fail verdict.

A bench of 45 to 60 seconds never sees a cost that grows with match time. This reads the log of a long run (a game's
tools/perf_bench.sh --sim-host 1 --seconds 600, or a dedicated server's soak) and prints one row per window:

  python3 gs_game_soak_curve.py LOG [--window 30] [--report-sec 5] [--warmup 60] [--max-growth 1.25] [--max-growth-ms 1.5] [--json OUT]

Lines read, in order of appearance (the sim server prints one set per report window of --report-sec seconds):
  SIM_HOST_TICK ms | p50 X p95 Y max Z ...      the tick cost of the window
  SOAK_SAMPLE k=v k=v ...                       anything else the game samples per window: memory_mb, nodes, objects, orphans,
                                                 and counters (shot_ring, shot_bracket, ...). Counters print as their last value
                                                 in the window plus the growth over it.

Verdict: the median p50 of the last windows against the median p50 of the first windows after --warmup seconds. Flat when
last <= first * --max-growth + --max-growth-ms. The limit is a state of the run (what the first minutes cost), never a fixed
millisecond number that a slower box would trip. Exit 0 flat, 1 grew, 2 too few windows (a run that is too short proves nothing).
"""
import argparse
import json
import re
import statistics
import sys

TICK = re.compile(r"SIM_HOST_TICK ms \| p50 ([\d.]+) p95 ([\d.]+) max ([\d.]+)")
SAMPLE = re.compile(r"SOAK_SAMPLE (.*)")


def parse(lines):
    """Each report window as a dict: p50, p95, max, plus the SOAK_SAMPLE keys that followed it."""
    windows = []
    for line in lines:
        m = TICK.search(line)
        if m:
            windows.append({"p50": float(m.group(1)), "p95": float(m.group(2)), "max": float(m.group(3))})
            continue
        m = SAMPLE.search(line)
        if m and windows:
            for pair in m.group(1).split():
                if "=" in pair:
                    k, v = pair.split("=", 1)
                    try:
                        windows[-1][k] = float(v)
                    except ValueError:
                        pass
    return windows


def bucket(windows, per):
    """Windows grouped [per] at a time: p50 and p95 are the median of the group, max the largest, samples the last."""
    out = []
    for i in range(0, len(windows) - per + 1, per):
        group = windows[i:i + per]
        row = {"p50": statistics.median(w["p50"] for w in group), "p95": statistics.median(w["p95"] for w in group), "max": max(w["max"] for w in group)}
        for k in group[-1]:
            if k not in row:
                row[k] = group[-1][k]
        out.append(row)
    return out


def verdict(rows, warmup_rows, max_growth, max_growth_ms, edge=3):
    body = rows[warmup_rows:]
    if len(body) < edge * 2:
        return 2, "too few windows after the warmup (%d, need %d)" % (len(body), edge * 2)
    first = statistics.median(r["p50"] for r in body[:edge])
    last = statistics.median(r["p50"] for r in body[-edge:])
    limit = first * max_growth + max_growth_ms
    flat = last <= limit
    return (0 if flat else 1), "tick p50 first %d windows %.2f ms, last %d windows %.2f ms, limit %.2f ms: %s" % (edge, first, edge, last, limit, "flat" if flat else "GREW")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("log")
    ap.add_argument("--window", type=float, default=30.0, help="seconds per printed row")
    ap.add_argument("--report-sec", type=float, default=5.0, help="seconds per SIM_HOST report window of the game")
    ap.add_argument("--warmup", type=float, default=60.0, help="seconds skipped before the first reference windows")
    ap.add_argument("--max-growth", type=float, default=1.25)
    ap.add_argument("--max-growth-ms", type=float, default=1.0)
    ap.add_argument("--json", default="")
    args = ap.parse_args()
    with open(args.log, errors="replace") as f:
        windows = parse(f)
    per = max(1, round(args.window / args.report_sec))
    rows = bucket(windows, per)
    keys = sorted({k for r in rows for k in r} - {"p50", "p95", "max"})
    print("%6s %8s %8s %8s %s" % ("t_s", "p50_ms", "p95_ms", "max_ms", " ".join(keys)))
    for i, r in enumerate(rows):
        print("%6d %8.2f %8.2f %8.2f %s" % ((i + 1) * args.window, r["p50"], r["p95"], r["max"], " ".join("%s=%g" % (k, r.get(k, 0)) for k in keys)))
    code, text = verdict(rows, round(args.warmup / args.window), args.max_growth, args.max_growth_ms)
    print("SOAK_CURVE %s" % text)
    if args.json:
        with open(args.json, "w") as f:
            json.dump({"window_s": args.window, "rows": rows, "verdict": text, "exit": code}, f)
    return code


if __name__ == "__main__":
    sys.exit(main())

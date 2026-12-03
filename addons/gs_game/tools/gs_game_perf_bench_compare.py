#!/usr/bin/env python3
"""Per-system tables of gs-profiler reports side by side.

  gs_game_perf_bench_compare.py REF RUN...            each RUN against REF (the first file)
  gs_game_perf_bench_compare.py --ab A1 B1 A2 B2 ...  group by label (LABEL=path; else A/B by position), mean B-A
  gs_game_perf_bench_compare.py --per-tick RUN...     the per-tick systems in ms per game tick (mean over the runs)
  gs_game_perf_bench_compare.py --check RUN...        only whether each run's world was alive (and on the map it asked for)
  gs_game_perf_bench_compare.py --tree DIR            the checkout's fingerprint as JSON (exit 5: a link of the main checkout missing)

Every mode flags an INERT run (almost no nodes entering the tree per tick: nothing fought) with a WARN line, prints
INVALID and exits 3; --ab then refuses to rank A against B.

Every mode prints a "load:" line when the log carries PERF_BENCH_LOAD (gs_game_perf_bench.sh: loadavg before/after, cores,
other godot and heavy processes, GPU utilisation, release/editor binary). A run is NOISY when load1 before or after exceeds
cores/2; compare and --ab warn when two runs' mean load1 differ by more than 2x or their binaries differ (debug vs release).

Two sides of an A/B must bench the same world: --ab prints each side's tree fingerprint (PERF_BENCH_TREE, from --tree:
commit, dirty files, every linked addon/content checkout at its rev, a path+size hash of the whole tree, an env hash) and
the map each run loaded, and prints FINGERPRINT MISMATCH and exits 4 when the runs differ in a link, a missing link, the
loaded map, the env or the box. Commit and content may differ (that is the A/B); --aa (an A/A run) requires them equal too.
--allow-diff KEY[,KEY] (or PERF_BENCH_ALLOW_DIFF) lets one through: map, env, box, missing, content, commit, links, link:NAME.
Sides whose mean movers differ more than 2x are flagged NOISY MOVERS (different worlds, or one side's match stalled).

A file is a profiler report (.json) or a log with PERF_BENCH_REPORT / PERF_BENCH_SIDECAR lines.
ms/frame differs with frame rate (2 ticks a frame at 50 ms, fewer on a faster box), so the
per-call column is the one to compare across machines; ms/frame is what a player feels.
"""
import hashlib
import json
import os
import re
import statistics
import subprocess
import sys

# A world where nothing happens (bots never fought, a match never started) adds almost no nodes: ~0.001 a tick, against
# 0.4-1.3 for a live 32-player match. Such a run's ms/tick reads as a speedup it is not (an idle sim-host bench was
# taken for a 20% win for a day). Below this many nodes entering the tree per physics tick, a run is INERT.
INERT_NODES_PER_TICK = float(os.environ.get("PERF_BENCH_INERT_PER_TICK", "0.05"))
# A game that moves its world without making nodes (runners on a trap course, hiders as props) is alive when this many
# Node3D subtrees moved over 1 m in the window (the sidecar's `movers`; older sidecars lack it and judge by nodes alone).
LIVE_MOVERS = int(os.environ.get("PERF_BENCH_LIVE_MOVERS", "3"))


NOISY_FRACTION = 0.5   # a run is noisy when load1 > cores * this
LOAD_SKEW = 2.0        # warn when two runs' load1 differ by more than this factor
MOVERS_SKEW = 2.0      # NOISY MOVERS when the sides' mean movers differ by more than this factor
MISMATCH = 4           # exit code: the runs did not bench the same world (fingerprint or map)
# Environment that changes what a run does; hashed (values may be secret), names listed.
ENV_PREFIXES = ("GPU_", "PERF_BENCH_", "GODOT_", "GS_", "HV_")
ENV_IGNORE = {"GODOT_ROOT", "PERF_BENCH_PROJECT", "PERF_BENCH_LOGS", "PERF_BENCH_ALLOW_DIFF", "PERF_BENCH_ALLOW_MISSING_LINKS"}
# The dirs gpu.sh does not upload (tree_hash's prune list).
SKIP_DIRS = {".godot", ".git", "screenshots"}


def git(d, *a):
    r = subprocess.run(["git", "-c", "safe.directory=*", "-C", d] + list(a), capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else ""


def link_entries(d):
    """The symlinks a checkout is wired with: top level, .stores and addons/* (tools/link_worktree.sh's set)."""
    out = []
    for sub in ("", "addons"):
        base = os.path.join(d, sub)
        if not os.path.isdir(base):
            continue
        for n in sorted(os.listdir(base)):
            if sub == "" and n.startswith(".") and n != ".stores":
                continue
            p = os.path.join(base, n)
            if os.path.islink(p):
                out.append(os.path.join(sub, n) if sub else n)
    return out


def link_state(target):
    """repo@rev[+dirty] of the checkout a link resolves into, or path:<realpath> outside git."""
    if not os.path.exists(target):
        return "dangling"
    d = target if os.path.isdir(target) else os.path.dirname(target)
    top = git(d, "rev-parse", "--show-toplevel")
    if not top:
        return "path:" + target
    rev = git(top, "rev-parse", "--short=12", "HEAD")
    dirty = git(top, "status", "--porcelain", "-uno")
    return "%s@%s%s" % (os.path.basename(top), rev, "+dirty" if dirty else "")


def content_hash(d):
    """Paths and sizes of everything gpu.sh uploads (links followed, loops cut): equal for two clean checkouts of a commit
    wired to the same links, whatever their mtimes (gpu.sh's own tree hash has mtimes, so it differs between worktrees)."""
    h = hashlib.md5()
    files = 0
    seen = set()
    for root, dirs, names in os.walk(d, followlinks=True):
        real = os.path.realpath(root)
        if real in seen:
            dirs[:] = []
            continue
        seen.add(real)
        dirs[:] = sorted(x for x in dirs if x not in SKIP_DIRS)
        rel = os.path.relpath(root, d)
        for n in sorted(names):
            if n == ".git":  # a worktree's .git file (a pointer, its size differs per worktree)
                continue
            try:
                size = os.stat(os.path.join(root, n)).st_size
            except OSError:
                size = -1
            h.update(("%s/%s %d\n" % (rel, n, size)).encode())
            files += 1
    return h.hexdigest()[:16], files


def env_hash():
    keys = sorted(k for k in os.environ if k.startswith(ENV_PREFIXES) and k not in ENV_IGNORE)
    return hashlib.md5("\n".join("%s=%s" % (k, os.environ[k]) for k in keys).encode()).hexdigest()[:12], keys


def tree(d):
    """The PERF_BENCH_TREE record of checkout d, and the links its main checkout has that it lacks."""
    d = os.path.realpath(d)
    common = git(d, "rev-parse", "--path-format=absolute", "--git-common-dir")
    main_dir = os.path.dirname(common) if common else ""
    missing = []
    if main_dir and os.path.realpath(main_dir) != d:
        missing = [n for n in link_entries(main_dir) if not os.path.exists(os.path.join(d, n))]
    links = {n: link_state(os.path.realpath(os.path.join(d, n))) for n in link_entries(d)}
    missing += [n for n, st in links.items() if st == "dangling" and n not in missing]
    content, files = content_hash(d)
    env, env_keys = env_hash()
    return {
        "dir": d, "main": main_dir, "commit": git(d, "rev-parse", "--short=12", "HEAD"),
        "dirty": len([x for x in git(d, "status", "--porcelain", "-uno").splitlines() if x]),
        "links": links, "missing": missing, "content": content, "files": files, "env": env, "env_keys": env_keys,
    }


def tree_main(d):
    rec = tree(d)
    print(json.dumps(rec, sort_keys=True))
    if rec["missing"]:
        fix = "tools/link_worktree.sh %s" % rec["main"] if os.path.exists(os.path.join(d, "tools/link_worktree.sh")) else \
            "link each like the main checkout (%s)" % rec["main"]
        print("perf_bench: %s lacks links its main checkout has: %s; it would bench another world (no maps: another map). "
              "Fix: %s, or PERF_BENCH_ALLOW_MISSING_LINKS=1" % (d, " ".join(rec["missing"]), fix), file=sys.stderr)
        return 5
    return 0


def load_stats(rec):
    """(max load1, cores, summary text, noisy) from a PERF_BENCH_LOAD record; (None, 0, "unknown", False) when no sample was taken."""
    if not rec:
        return None, 0, "load: not recorded (older log)", False
    samples = [rec.get(k) for k in ("before", "after")]
    good = [x for x in samples if isinstance(x, dict)]
    if not good:
        return None, 0, "load: unknown (box %s did not answer) binary %s" % (rec.get("box", "?"), rec.get("binary", "?")), False
    cores = good[0]["cores"]
    peak = max(x["load1"] for x in good)
    noisy = peak > cores * NOISY_FRACTION

    def one(x):
        return "unknown" if not isinstance(x, dict) else "%.2f" % x["load1"]
    other = good[-1]
    text = "load: %s load1 %s -> %s of %d cores, godot procs %d, heavy procs %d, gpu %d%%, binary %s%s" % (
        rec.get("box", "?"), one(samples[0]), one(samples[1]), cores, other["godot_procs"], other["heavy_procs"], other["gpu_util"],
        rec.get("binary", "?"), "  NOISY (load1 > cores/2: do not trust this run's timings)" if noisy else "")
    return peak, cores, text, noisy


def load_skew_warnings(peak_a, bin_a, peak_b, bin_b):
    """WARN lines when two runs (or sides) were taken under different load1 (None = unknown) or binaries."""
    out = []
    if peak_a is not None and peak_b is not None:
        lo, hi = sorted((max(peak_a, 0.01), max(peak_b, 0.01)))
        if hi / lo > LOAD_SKEW:
            out.append("WARN LOAD SKEW: load1 %.2f vs %.2f (more than %.0fx apart): the box was not equally busy, the difference may be noise" % (peak_a, peak_b, LOAD_SKEW))
    if bin_a and bin_b and bin_a != bin_b:
        out.append("WARN BINARY DIFFERS: %s vs %s (editor and release frame times are not comparable)" % (bin_a, bin_b))
    return out


def activity(report, side):
    """(nodes_added, nodes_added per tick, movers or -1) of the measured window, or None when the log carries no node count."""
    side = side or {}
    if "nodes_added" in side:
        return side["nodes_added"], side.get("nodes_added_per_tick", 0.0), side.get("movers", -1)
    eng = report.get("engine") or {}
    if "nodes_added" in eng:
        return eng["nodes_added"], eng.get("nodes_added_per_tick", 0.0), -1
    return None


def inert_note(head):
    """A loud line when the run's world was dead (not a result), else ""."""
    if head["inert"]:
        return "WARN INERT RUN: nodes_added %d (%.3f/tick, limit %.2f), movers %d (live from %d): the world did not play (no fights, no match?); its timings are INVALID, do not rank them" % (
            head["nodes_added"], head["nodes_per_tick"], INERT_NODES_PER_TICK, head["movers"], LIVE_MOVERS)
    return ""


# Engine stderr that can land inside the one long report line (stdout and stderr share the log, unbuffered).
STDERR_MARKERS = ("PERF_", "ERROR:", "WARNING:", "USER ERROR:", "USER WARNING:", "SCRIPT ERROR:", "   at:", "gpu")


def strip_spliced_stderr(line):
    """The line up to the first stderr message written into it without a newline before it (an exit-time
    `ERROR: Pages in use exist at exit in PagedAllocator: ...` lands mid-line, its `at:` line and the rest of the
    report follow on later lines); the line as is when nothing was spliced in."""
    cut = len(line)
    for marker in STDERR_MARKERS[1:6]:
        at = line.find(marker)
        if 0 < at < cut:
            cut = at
    return line[:cut]


def parse_report(first, after):
    """The report JSON; when the engine's stderr (a leaked-texture ERROR and its `at:` line, other PERF_ lines) landed in the middle of the one long line, the rest of it is a later stray line: drop the stderr text spliced into the line and join the stray lines on until it parses."""
    try:
        return json.loads(first)
    except json.JSONDecodeError:
        pass
    joined = strip_spliced_stderr(first)
    for line in after:
        if line.startswith(STDERR_MARKERS):
            continue
        joined += strip_spliced_stderr(line)
        try:
            return json.loads(joined)
        except json.JSONDecodeError:
            continue
    raise ValueError("PERF_BENCH line is cut and could not be rejoined")


# gpu.sh's upload line: "uploaded NAME (tree H) to BOX" or "NAME (tree H) is already on BOX".
GPU_TREE = re.compile(r"^gpu\.sh: .*\(tree ([0-9a-f]+)\)")


def load(path):
    label = None
    if "=" in path and not path.startswith("/") and path.split("=", 1)[0].isidentifier():
        label, path = path.split("=", 1)
    report = side = loadrec = treerec = gpu_tree = None
    with open(path) as f:
        text = f.read()
    if text.lstrip().startswith("{"):
        report = json.loads(text)
    else:
        lines = text.splitlines()
        for at, line in enumerate(lines):
            if line.startswith("PERF_BENCH_REPORT "):
                report = parse_report(line.split(" ", 1)[1], lines[at + 1:])
            elif line.startswith("PERF_BENCH_SIDECAR "):
                side = parse_report(line.split(" ", 1)[1], lines[at + 1:])
            elif line.startswith("PERF_BENCH_LOAD "):
                loadrec = json.loads(line.split(" ", 1)[1])
            elif line.startswith("PERF_BENCH_TREE "):
                treerec = json.loads(line.split(" ", 1)[1])
            elif gpu_tree is None:
                m = GPU_TREE.search(line)
                if m:
                    gpu_tree = m.group(1)
    if report is None:
        sys.exit(f"{path}: no report in it")
    frames = max(report.get("frames", 1), 1)
    rows = {}
    for s in report.get("systems", []):
        rows[s["system"]] = {"ms": s["ms"] / frames, "call": s["ms"] / max(s["calls"], 1), "calls": s["calls"] / frames}
    for k, v in report.get("phases", {}).items():
        rows["phase." + k] = {"ms": v / frames, "call": v / frames, "calls": 1}
    rows = renamed_prefix(rows, path)
    # What the engine spends in physics beyond the game's own physics section.
    pre = game_prefix(rows)
    if "phase.physics" in rows and pre + "physics" in rows:
        rest = rows["phase.physics"]["ms"] - rows[pre + "physics"]["ms"]
        rows["engine.physics_outside_game"] = {"ms": rest, "call": rest, "calls": 1}
    if side:
        for k, v in side.get("per_frame", {}).items():
            if k.endswith("_ms"):
                rows["engine." + k] = {"ms": v, "call": v, "calls": 1}
        for k, v in side.get("motor_queries", {}).items():
            rows["query." + k] = {"ms": v["ms_per_frame"], "call": v["us_each"] / 1000.0, "calls": v["per_frame"]}
    act = activity(report, side)
    head = {
        "inert": act is not None and act[1] < INERT_NODES_PER_TICK and act[2] < LIVE_MOVERS,
        "nodes_added": act[0] if act else -1, "nodes_per_tick": act[1] if act else -1.0, "movers": act[2] if act else -1,
        "p50": report.get("p50_ms", 0.0), "p95": report.get("p95_ms", 0.0), "p99": report.get("p99_ms", 0.0),
        "frames": report.get("frames", 0),
        "load": loadrec,
        "ticks/frame": rows.get(pre + "physics", {}).get("calls", (side or {}).get("ticks_per_frame", 0.0)),
        "ticks/sec": (side or {}).get("ticks_per_sec", 0.0),
        # Ticks real time asked for and the step cap dropped (older sidecars: from tick_hz and ticks/sec).
        "dropped/sec": (side or {}).get("dropped_per_sec", max((side or {}).get("tick_hz", 0) - (side or {}).get("ticks_per_sec", 0.0), 0.0)),
        "dropped": (side or {}).get("dropped_ticks", -1),
        # The bench's own clock, the same with and without a profiler: {avg, p50, p95, p99, max}.
        "frame_ms": (side or {}).get("frame_ms", {}),
        "profiler": (side or {}).get("profiler", "record"),
        "box": (side or {}).get("adapter") or (side or {}).get("display", "") or "owner",
        # `--first-use 1` rows: [{name, base_ms, worst_ms, over_ms, at, compiles}].
        "first_use": (side or {}).get("first_use", []),
        # Frames by the physics ticks they ran: {"0".."3": {frames, share, p50_ms, p95_ms, physics, script, render, prev_ms, over, systems}}.
        "ticks_hist": (side or {}).get("ticks_hist", {}),
        # The map asked for and the one the game ended up on (older sidecars: no map_loaded, "").
        "map": (side or {}).get("map", ""), "map_loaded": (side or {}).get("map_loaded", ""),
        "tree": treerec, "gpu_tree": gpu_tree,
    }
    return label, path, head, rows


def ticks_hist_table(groups):
    """Frames by physics ticks run, per label (means over its runs): share, frame p50/p95, phase ms, the frame before, top spans."""
    if not any(h["ticks_hist"] for _, heads in groups for h in heads):
        return
    print()
    print("frames by physics ticks: share, frame p50/p95 ms, physics (per tick), script, render, prev frame ms, share over 16.7 ms, share after one")
    for label, heads in groups:
        hists = [h["ticks_hist"] for h in heads if h["ticks_hist"]]
        for k in sorted({k for hh in hists for k in hh}, key=int):
            rows = [hh[k] for hh in hists if k in hh]
            m = lambda f: statistics.mean(r[f] for r in rows)
            print("%-6s %s%s ticks  %5.1f%%  p50 %5.1f p95 %5.1f  phys %5.2f (%5.2f/tick) script %5.2f render %5.2f  prev %5.1f  over %5.1f%%  after-over %5.1f%%" % (
                label, k, "+" if k == "3" else " ", 100 * m("share"), m("p50_ms"), m("p95_ms"), m("physics"), m("physics_per_tick"),
                m("script"), m("render"), m("prev_ms"), 100 * m("over"), 100 * m("prev_over")))
            spans = {}
            for r in rows:
                for n, v in r.get("systems", {}).items():
                    spans[n] = spans.get(n, 0.0) + v / len(rows)
            top = sorted(spans.items(), key=lambda kv: -kv[1])[:10]
            print("%-6s          spans/frame: %s" % ("", "  ".join("%s %.2f" % kv for kv in top)))


def game_prefix(rows):
    """The game's own system prefix ("fc.", "zz."): the one in front of a `physics` system that is not the engine's."""
    for k in rows:
        if k.endswith(".physics") and not k.startswith(("phase.", "engine.")):
            return k[: -len("physics")]
    return "game."


# A renamed game's old system prefix, to the one it has now, so a reference recorded before the rename lines up with a
# run after it: Fatal Contact's systems carried the old FC name's prefix until 2026-11.
RENAMED_PREFIXES = {"arena.": "fc."}


def renamed_prefix(rows, path):
    """The rows with a renamed game's old system prefix read as the new one, and a WRN naming the old one on stderr."""
    pre = game_prefix(rows)
    new = RENAMED_PREFIXES.get(pre)
    if new is None:
        return rows
    print("WRN   %s: systems carry the legacy prefix %r, read as %r" % (path, pre, new), file=sys.stderr)
    return {(new + k[len(pre):] if k.startswith(pre) else k): v for k, v in rows.items()}


def pct(a, b):
    return (b - a) / a * 100.0 if a > 1e-9 else float("nan")


def order(rows, top):
    keys = sorted(rows, key=lambda k: -rows[k]["ms"])
    keep = [k for k in keys if not k.startswith(("phase.", "engine.", "query."))][:top]
    return keep + sorted(k for k in keys if k.startswith("phase.")) + sorted(k for k in keys if k.startswith(("engine.", "query.")))


def compare(files, top):
    ref = load(files[0])
    runs = [load(f) for f in files[1:]]
    def ticks(h):
        return "ticks/frame %.2f  ticks/sec %.1f  dropped %.1f/s (%d)" % (h["ticks/frame"], h["ticks/sec"], h["dropped/sec"], h["dropped"])

    print("ref %s  p50 %.1f ms  p95 %.1f  p99 %.1f  frames %d  %s" % (ref[1], ref[2]["p50"], ref[2]["p95"], ref[2]["p99"], ref[2]["frames"], ticks(ref[2])))
    for r in runs:
        print("run %s  p50 %.1f ms (%+.0f%%)  p95 %.1f  p99 %.1f  frames %d  %s  [%s]" % (
            r[1], r[2]["p50"], pct(ref[2]["p50"], r[2]["p50"]), r[2]["p95"], r[2]["p99"], r[2]["frames"], ticks(r[2]), r[2]["box"]))
    for r in [ref] + runs:
        print("%s: %s" % (r[1], load_stats(r[2]["load"])[2]))
    for r in runs:
        for w in load_skew_warnings(load_stats(ref[2]["load"])[0], (ref[2]["load"] or {}).get("binary"),
                                    load_stats(r[2]["load"])[0], (r[2]["load"] or {}).get("binary")):
            print("%s: %s" % (r[1], w))
    bad = [r for r in runs if r[2]["inert"]]
    for r in bad:
        print("%s: %s" % (r[1], inert_note(r[2])))
    print()
    print("%-32s %9s %9s" % ("system", "ref ms/f", "ms/call") + "".join(" | %8s %7s %8s %7s" % ("ms/f", "d%", "ms/call", "d%") for _ in runs))
    for k in order(ref[3], top):
        a = ref[3][k]
        line = "%-32s %9.2f %9.4f" % (k, a["ms"], a["call"])
        for r in runs:
            b = r[3].get(k)
            if b is None:
                line += " | %8s %7s %8s %7s" % ("-", "", "-", "")
            else:
                line += " | %8.2f %+6.0f%% %8.4f %+6.0f%%" % (b["ms"], pct(a["ms"], b["ms"]), b["call"], pct(a["call"], b["call"]))
        print(line)
    extra = sorted({k for r in runs for k in r[3]} - set(ref[3]))
    for k in extra:
        line = "%-32s %9s %9s" % (k, "-", "-")
        for r in runs:
            b = r[3].get(k)
            line += " | %8.2f %7s %8.4f %7s" % (b["ms"], "", b["call"], "") if b else " | %8s %7s %8s %7s" % ("-", "", "-", "")
        print(line)
    if bad:
        print()
        print("INVALID: %d of %d run(s) INERT (see WARN above); this table is not a result" % (len(bad), len(runs)))
        return 3
    return 0


def first_use_table(groups):
    """Per first-use name, each label's worst frame (mean and per run) and pipelines compiled: [(label, [head, ...])]."""
    names = []
    for _, heads in groups:
        for h in heads:
            for r in h["first_use"]:
                if r["name"] not in names:
                    names.append(r["name"])
    if not names:
        return
    print()
    print("%-28s" % "first use (worst frame ms)" + "".join(" | %-8s %9s %-24s %8s" % (l, "mean", "runs", "compiles") for l, _ in groups))
    for n in names:
        line = "%-28s" % n
        for _, heads in groups:
            rows = [r for h in heads for r in h["first_use"] if r["name"] == n]
            if not rows:
                line += " | %-8s %9s %-24s %8s" % ("", "-", "", "")
                continue
            line += " | %-8s %9.1f %-24s %8.1f" % ("", statistics.mean(r["worst_ms"] for r in rows),
                " ".join("%.0f" % r["worst_ms"] for r in rows)[:24], statistics.mean(r["compiles"] for r in rows))
        print(line)


def wrong_world(head):
    """WARN lines for a run that did not bench the world it asked for: another map, links missing from its checkout."""
    out = []
    if head["map"] and head["map_loaded"] and head["map"] != head["map_loaded"]:
        out.append("WARN WRONG MAP: asked for %s, ran on %s" % (head["map"], head["map_loaded"]))
    if head["tree"] and head["tree"].get("missing"):
        out.append("WARN MISSING LINKS: %s (the main checkout has them)" % " ".join(head["tree"]["missing"]))
    return out


def tree_text(head):
    t = head["tree"]
    if not t:
        return "tree: none in this log (older bench)"
    return "tree: %s%s content %s (%d files) env %s map %s gpu %s links %d%s" % (
        t.get("commit", "?"), " +%d dirty" % t["dirty"] if t.get("dirty") else "", t.get("content", "?"), t.get("files", 0),
        t.get("env", "?"), head["map_loaded"] or head["map"] or "?", head["gpu_tree"] or "?", len(t.get("links", {})),
        " MISSING " + " ".join(t["missing"]) if t.get("missing") else "")


def fingerprint_problems(runs, allow, aa):
    """Why the runs [(label, head)] did not bench the same world; [] when they did. allow: keys let through."""
    out = []
    for lab, h in runs:
        if h["map"] and h["map_loaded"] and h["map"] != h["map_loaded"] and "map" not in allow:
            out.append("%s asked for map %s but ran on %s" % (lab, h["map"], h["map_loaded"]))
        if h["tree"] and h["tree"].get("missing") and "missing" not in allow:
            out.append("%s lacks links its main checkout has: %s" % (lab, " ".join(h["tree"]["missing"])))

    def differ(key, values):
        vals = sorted({v for _, v in values}, key=str)
        if len(vals) > 1 and key not in allow:
            out.append("%s differs: %s" % (key, "; ".join("%s=%s" % (l, v) for l, v in values)))

    differ("map", [(l, h["map_loaded"] or h["map"]) for l, h in runs])
    differ("box", [(l, h["box"]) for l, h in runs])
    trees = [(l, h["tree"]) for l, h in runs if h["tree"]]
    if len(trees) < len(runs):
        if trees:
            out.append("some runs have no tree fingerprint (older bench): %s" % " ".join(l for l, h in runs if not h["tree"]))
        return out
    differ("env", [(l, t.get("env")) for l, t in trees])
    if "links" not in allow:
        names = sorted({n for _, t in trees for n in t.get("links", {})})
        for n in names:
            differ("link:" + n, [(l, t.get("links", {}).get(n, "absent")) for l, t in trees])
    if aa:
        differ("commit", [(l, "%s+%d" % (t.get("commit"), t.get("dirty", 0))) for l, t in trees])
        differ("content", [(l, t.get("content")) for l, t in trees])
    return out


def movers_noise(ga, gb):
    ma = [h["movers"] for h, _ in ga if h["movers"] >= 0]
    mb = [h["movers"] for h, _ in gb if h["movers"] >= 0]
    if not ma or not mb:
        return None
    a, b = statistics.mean(ma), statistics.mean(mb)
    if max(a, b) / max(min(a, b), 1.0) > MOVERS_SKEW:
        return "NOISY MOVERS: mean movers %.1f vs %.1f (more than %.0fx apart): the sides did not play the same match" % (a, b, MOVERS_SKEW)
    return None


def check(files):
    """Only the inert test, for a report-only run (no reference profile): 3 when any file is an inert run, 4 when one ran on
    another map than it asked for or from a checkout missing links."""
    code = 0
    for f in files:
        head = load(f)[2]
        for w in wrong_world(head):
            print("%s: %s" % (f, w))
            code = code or MISMATCH
        note = inert_note(head)
        if note:
            print("%s: %s" % (f, note))
            code = 3
        elif head["nodes_added"] < 0:
            print("%s: note: no nodes_added in this log (older bench), activity not checked" % f)
        else:
            print("%s: world active (nodes_added %d, %.3f/tick, movers %d)" % (f, head["nodes_added"], head["nodes_per_tick"], head["movers"]))
        print("%s: %s" % (f, load_stats(head["load"])[2]))
        print("%s: %s" % (f, tree_text(head)))
        if head["first_use"]:
            first_use_table([("run", [head])])
        ticks_hist_table([("run", [head])])
    return code


def ab(files, top, allow=(), aa=False):
    groups = {}
    runs = []
    for i, f in enumerate(files):
        label, path, head, rows = load(f)
        groups.setdefault(label or "AB"[i % 2], []).append((head, rows))
        runs.append(("%s%d" % (label or "AB"[i % 2], len(groups[label or "AB"[i % 2]])), head))
        if head["inert"]:
            groups.setdefault("_inert", []).append("%s %s" % (label or "AB"[i % 2], path))
    dead = groups.pop("_inert", [])
    if len(groups) == 2:
        first_use_table([(l, [h for h, _ in g]) for l, g in groups.items()])
        ticks_hist_table([(l, [h for h, _ in g]) for l, g in groups.items()])
    if dead:
        print("WARN INERT RUN(S): the world did not play (nodes_added below %.2f per tick), so their timings say nothing about the code:" % INERT_NODES_PER_TICK)
        for d in dead:
            print("  " + d)
        print("INVALID: not ranking A against B while any run is inert (a dead match reads as a speedup)")
        return 3
    if len(groups) != 2:
        sys.exit("--ab needs exactly two labels")
    (la, ga), (lb, gb) = groups.items()
    for lab, h in runs:
        print("%s: %s movers %d" % (lab, tree_text(h), h["movers"]))
    bad = fingerprint_problems(runs, set(allow), aa)
    if bad:
        print("FINGERPRINT MISMATCH: the runs did not bench the same world, so their difference is not the code's:")
        for b in bad:
            print("  " + b)
        print("INVALID: not ranking A against B (exit %d; --allow-diff KEY or PERF_BENCH_ALLOW_DIFF lets an expected difference through)" % MISMATCH)
        return MISMATCH
    noise = movers_noise(ga, gb)
    if noise:
        print(noise)
    for lab, g in ((la, ga), (lb, gb)):
        for h, _ in g:
            if h["load"] is not None:
                print("%s: %s" % (lab, load_stats(h["load"])[2]))
    loads = [[load_stats(h["load"])[0] for h, _ in g] for g in (ga, gb)]
    means = [statistics.mean(x for x in l if x is not None) if any(x is not None for x in l) else None for l in loads]
    bins = [(g[0][0]["load"] or {}).get("binary") for g in (ga, gb)]
    for w in load_skew_warnings(means[0], bins[0], means[1], bins[1]):
        print(w)

    def stat(g, key, field="ms"):
        vals = [rows[key][field] for _, rows in g if key in rows]
        return (statistics.mean(vals), min(vals), max(vals)) if vals else None

    pa = [h["p50"] for h, _ in ga]
    pb = [h["p50"] for h, _ in gb]
    print("%s: %d runs, p50 %s ms   %s: %d runs, p50 %s ms   delta %+.2f ms (%+.1f%%)" % (
        la, len(ga), " ".join("%.1f" % v for v in pa), lb, len(gb), " ".join("%.1f" % v for v in pb),
        statistics.mean(pb) - statistics.mean(pa), pct(statistics.mean(pa), statistics.mean(pb))))
    # Sim speed beside the frame: a cheaper tick can buy catch-up ticks instead of a shorter frame, so p50 alone misleads.
    for key in ("ticks/sec", "dropped/sec"):
        va = [h[key] for h, _ in ga]
        vb = [h[key] for h, _ in gb]
        print("%s: %s %s ->  %s: %s %s   delta %+.2f (%+.1f%%)" % (
            la, key, " ".join("%.1f" % v for v in va), lb, key, " ".join("%.1f" % v for v in vb),
            statistics.mean(vb) - statistics.mean(va), pct(statistics.mean(va), statistics.mean(vb))))
    qa = [h["p99"] for h, _ in ga]
    qb = [h["p99"] for h, _ in gb]
    print("%s p99 %s ms   %s p99 %s ms   delta %+.2f ms" % (
        la, " ".join("%.1f" % v for v in qa), lb, " ".join("%.1f" % v for v in qb), statistics.mean(qb) - statistics.mean(qa)))
    # The bench's own frame clock: the measure that holds when one side runs without a profiler.
    if all(h["frame_ms"] for h, _ in ga + gb):
        print("profiler: %s %s, %s %s" % (la, ga[0][0]["profiler"], lb, gb[0][0]["profiler"]))
        for key in ("avg", "p50", "p95", "p99"):
            fa = [h["frame_ms"][key] for h, _ in ga]
            fb = [h["frame_ms"][key] for h, _ in gb]
            noise = "noise" if (min(fb) <= max(fa) and min(fa) <= max(fb)) else ""
            print("bench clock %-4s %s %s ms   %s %s ms   delta %+.3f ms (%+.1f%%)  %s" % (
                key, la, " ".join("%.2f" % v for v in fa), lb, " ".join("%.2f" % v for v in fb),
                statistics.mean(fb) - statistics.mean(fa), pct(statistics.mean(fa), statistics.mean(fb)), noise))
    print()
    print("%-32s %9s %15s %9s %15s %9s %7s  %s" % ("system (ms/frame)", la, "range", lb, "range", "delta", "d%", "noise?"))
    for k in order({**gb[0][1], **ga[0][1]}, top):
        a, b = stat(ga, k), stat(gb, k)
        if a is None or b is None:
            continue
        # A delta inside both runs' spread is not a result.
        noise = "noise" if (b[1] <= a[2] and a[1] <= b[2]) else ""
        print("%-32s %9.2f %7.2f-%-7.2f %9.2f %7.2f-%-7.2f %+9.2f %+6.1f%%  %s" % (k, a[0], a[1], a[2], b[0], b[1], b[2], b[0] - a[0], pct(a[0], b[0]), noise))
    # A cheaper tick can buy more catch-up ticks a frame instead of a shorter frame (a tick budget),
    # so the per-call cost of the per-tick systems is the direct measure of a sim change.
    print()
    print("%-32s %9s %15s %9s %15s %9s %7s  %s" % ("per call (ms) / ticks", la, "range", lb, "range", "delta", "d%", "noise?"))
    pre = game_prefix(ga[0][1])
    for k in [pre + n for n in ["physics", "game_tick", "tick_players", "p_controller", "p_weapons",
                                "p_hulls", "bots", "bot_brain", "tick_world",
                                "pl_pre", "pl_sim", "pl_post", "p_pre", "p_hitbox", "p_wctx"]]:
        a, b = stat(ga, k, "call"), stat(gb, k, "call")
        if a is None or b is None:
            continue
        noise = "noise" if (b[1] <= a[2] and a[1] <= b[2]) else ""
        print("%-32s %9.4f %7.4f-%-7.4f %9.4f %7.4f-%-7.4f %+9.4f %+6.1f%%  %s" % (k, a[0], a[1], a[2], b[0], b[1], b[2], b[0] - a[0], pct(a[0], b[0]), noise))
    ta = [h["ticks/frame"] for h, _ in ga]
    tb = [h["ticks/frame"] for h, _ in gb]
    print("%-32s %9.2f %15s %9.2f" % ("ticks/frame", statistics.mean(ta), "", statistics.mean(tb)))
    # Simulated ticks per wall second: the game's speed (66 is real time).
    sa = [h["ticks/sec"] for h, _ in ga]
    sb = [h["ticks/sec"] for h, _ in gb]
    print("%-32s %9.2f %15s %9.2f" % ("ticks/sec (sim speed)", statistics.mean(sa), "", statistics.mean(sb)))
    da = [h["dropped/sec"] for h, _ in ga]
    db = [h["dropped/sec"] for h, _ in gb]
    print("%-32s %9.2f %15s %9.2f" % ("dropped ticks/sec", statistics.mean(da), "", statistics.mean(db)))
    return 0


def per_tick(files, top):
    runs = [load(f) for f in files]
    for r in runs:
        if r[2]["inert"]:
            print("%s: %s" % (r[1], inert_note(r[2])))
    heads = [r[2] for r in runs]
    print("%d run(s)  p50 %s ms  p99 %s  ticks/frame %s  ticks/sec %s  dropped/sec %s" % (
        len(runs), " ".join("%.1f" % h["p50"] for h in heads), " ".join("%.1f" % h["p99"] for h in heads),
        " ".join("%.2f" % h["ticks/frame"] for h in heads), " ".join("%.1f" % h["ticks/sec"] for h in heads),
        " ".join("%.1f" % h["dropped/sec"] for h in heads)))
    print("%-32s %10s %10s %9s" % ("system", "ms/tick", "us/call", "calls/tick"))
    pre = game_prefix(runs[0][3])
    keys = [k for k in order(runs[0][3], top) if k.startswith(pre) or k.startswith("query.")]
    for k in keys:
        vals = [(r[3][k]["ms"] / max(r[2]["ticks/frame"], 1e-9), r[3][k]["call"] * 1000.0, r[3][k]["calls"] / max(r[2]["ticks/frame"], 1e-9))
                for r in runs if k in r[3]]
        if not vals:
            continue
        print("%-32s %10.3f %10.1f %9.1f" % (k, statistics.mean(v[0] for v in vals), statistics.mean(v[1] for v in vals), statistics.mean(v[2] for v in vals)))
    if any(r[2]["inert"] for r in runs):
        print("INVALID: inert run(s) above")
        return 3
    return 0


def main():
    args = sys.argv[1:]
    top = 40
    if "--top" in args:
        i = args.index("--top")
        top = int(args[i + 1])
        del args[i:i + 2]
    if not args:
        sys.exit(__doc__)
    allow = {x for x in os.environ.get("PERF_BENCH_ALLOW_DIFF", "").split(",") if x}
    if "--allow-diff" in args:
        i = args.index("--allow-diff")
        allow |= {x for x in args[i + 1].split(",") if x}
        del args[i:i + 2]
    aa = "--aa" in args
    if aa:
        args.remove("--aa")
    if not args:
        sys.exit(__doc__)
    if args[0] == "--tree":
        code = tree_main(args[1])
    elif args[0] == "--ab":
        code = ab(args[1:], top, allow, aa)
    elif args[0] == "--per-tick":
        code = per_tick(args[1:], top)
    elif args[0] == "--check":
        code = check(args[1:])
    else:
        code = compare(args, top)
    sys.exit(code)


if __name__ == "__main__":
    main()

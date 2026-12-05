#!/usr/bin/env python3
"""Machine-readable results of the visual QA capture scenes (docs/visual-qa.md, "Avatar, animation and view-model checks").

  gs_game_qa_results.py LOG [LOG ...] [--out results.json] [--checks avatar_,smooth_,vm_] [--ingest ITEM] [--label TEXT]

Reads every `VISUALQA {json}` line of the logs (a capture scene's stdout, gs_game_visual_qa_shot.sh's log), keeps the rows
whose check starts with one of --checks (default all), and writes one JSON document (schema gs-qa-checks/1): per clip its
rows and verdict, plus a summary by check and the failing clips. --ingest posts the summary as a note on the Nightly item
(`nightly note ITEM --by visual-qa`, stdin; GS_QA_NIGHTLY overrides the command, for tests).

Exit 0 when every kept row passes, 1 when one fails or a clip was skipped (it was not checked), 2 on no verdict lines or a
usage error, 3 when the ingest itself failed.
"""
import argparse
import json
import os
import shlex
import subprocess
import sys

SCHEMA = "gs-qa-checks/1"
PREFIX = "VISUALQA {"


def read_lines(paths):
    """The VISUALQA verdict dicts in the logs, in order; malformed lines are reported, not fatal."""
    out, bad = [], 0
    for path in paths:
        with open(path, errors="replace") as f:
            for line in f:
                if not line.startswith(PREFIX):
                    continue
                try:
                    out.append(json.loads(line[len("VISUALQA "):]))
                except json.JSONDecodeError:
                    bad += 1
    return out, bad


def keep(check, prefixes):
    return not prefixes or any(check.startswith(p) for p in prefixes)


def build(verdicts, prefixes, label=""):
    """The results document from the verdict dicts."""
    clips, by_check, failing, skipped = [], {}, [], []
    for v in verdicts:
        name = "%s/%s" % (v.get("item", "?"), v.get("clip", "?"))
        if v.get("status") == "skip":
            skipped.append({"clip": name, "why": v.get("why", "")})
            continue
        rows = [r for r in v.get("checks", []) if keep(str(r.get("check", "")), prefixes)]
        fails = [r for r in rows if not r.get("pass", False) and not r.get("skip", False)]
        for r in rows:
            s = by_check.setdefault(r["check"], {"pass": 0, "fail": 0, "skip": 0})
            s["skip" if r.get("skip") else ("pass" if r.get("pass") else "fail")] += 1
        clips.append({"item": v.get("item"), "clip": v.get("clip"), "pass": not fails, "frames": v.get("frames"), "fps": v.get("fps"), "rows": rows})
        if fails:
            failing.append({"clip": name, "fail": ["%s %s (limit %s) %s" % (r["check"], r.get("value"), r.get("limit"), r.get("note", "")) for r in fails]})
    ok = bool(clips) and not failing and not skipped
    return {"schema": SCHEMA, "label": label, "pass": ok, "clips": len(clips), "failing": failing, "skipped": skipped, "by_check": by_check, "results": clips}


def summary(doc):
    """A short plain-text note of the document (for Nightly)."""
    lines = ["visual QA %s: %s, %d clips, %d failing, %d skipped" % (doc["label"] or "run", "PASS" if doc["pass"] else "FAIL", doc["clips"], len(doc["failing"]), len(doc["skipped"]))]
    for check in sorted(doc["by_check"]):
        s = doc["by_check"][check]
        lines.append("  %-20s pass %d fail %d skip %d" % (check, s["pass"], s["fail"], s["skip"]))
    for f in doc["failing"][:20]:
        lines.append("FAIL %s: %s" % (f["clip"], "; ".join(f["fail"])))
    for s in doc["skipped"][:20]:
        lines.append("SKIP %s: %s" % (s["clip"], s["why"]))
    return "\n".join(lines) + "\n"


def ingest(item, text):
    cmd = shlex.split(os.environ.get("GS_QA_NIGHTLY", "nightly")) + ["note", item, "--by", "visual-qa"]
    try:
        return subprocess.run(cmd, input=text, text=True, timeout=60).returncode
    except (OSError, subprocess.TimeoutExpired) as e:
        print("qa_results: ingest failed: %s" % e, file=sys.stderr)
        return 1


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("logs", nargs="+")
    ap.add_argument("--out", default="")
    ap.add_argument("--checks", default="", help="comma-separated check name prefixes to keep (default all)")
    ap.add_argument("--ingest", default="", metavar="ITEM")
    ap.add_argument("--label", default="")
    a = ap.parse_args(argv)
    try:
        verdicts, bad = read_lines(a.logs)
    except OSError as e:
        print("qa_results: %s" % e, file=sys.stderr)
        return 2
    if bad:
        print("qa_results: %d malformed VISUALQA lines skipped" % bad, file=sys.stderr)
    if not verdicts:
        print("qa_results: no VISUALQA lines in %s" % ", ".join(a.logs), file=sys.stderr)
        return 2
    doc = build(verdicts, [p for p in a.checks.split(",") if p], a.label)
    if a.out:
        with open(a.out, "w") as f:
            json.dump(doc, f, indent=1)
    text = summary(doc)
    sys.stdout.write(text)
    if a.ingest and ingest(a.ingest, text) != 0:
        return 3
    return 0 if doc["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""The arms gate's verdict (docs/real-match.md "Arms gate"): reads the REALMATCH_ARMS lines a real-match capture printed
(qa/gs_game_real_match.gd measures every first-person frame with qa/gs_game_arms_gate.gd) and fails when any frame was
over a limit: the view model covering too much of the view, drawn against the near plane, arms drifting in size from that
weapon's first draw, or the held weapon not drawn. Deterministic, no LLM: gs_game_visual_judge.sh runs it before any judge
and gs_game_real_match.sh after the capture.
  gs_game_arms_gate.py [--allow-none] [--only ,item,] [--anims ,clip,] [--soak-min N] [--verdict OUT.json --round N] LOG...
--only/--anims: the judge's comma-wrapped filters. --soak-min N: the swap_soak clip must have measured at least N swaps per
item it ran on (and at least one item). --verdict: on failure, writes a judge-shaped verdict.json (production_ready false,
one arms-gate defect per item, clip and weapon) that the judge's file_defects files in Nightly.
No frame measured is a failure of its own (exit 4, no verdict written: the capture is at fault, not the art), unless
--allow-none says the capture has no first-person layer (a map roam, a lab scene, a game with no view model).
Exit: 0 clean, 1 over a limit or too few soak swaps, 2 usage, 4 nothing measured."""
import argparse, json, os, sys
from collections import OrderedDict

PREFIX = "REALMATCH_ARMS "


def read(logs, only, anims):
    rows = []
    for path in logs:
        try:
            f = open(path, errors="replace")
        except OSError:
            continue
        with f:
            for line in f:
                at = line.find(PREFIX)
                if at < 0:
                    continue
                try:
                    r = json.loads(line[at + len(PREFIX):])
                except ValueError:
                    continue
                if not isinstance(r, dict):
                    continue
                item, clip = str(r.get("item", "")), str(r.get("clip", ""))
                if only and ",%s," % item not in only:
                    continue
                if anims and ",%s," % clip not in anims:
                    continue
                rows.append(r)
    # A log read twice (the capture log and a copy) counts each frame once.
    seen, out = set(), []
    for r in rows:
        k = (r.get("item"), r.get("clip"), r.get("frame"), r.get("how"))
        if k not in seen:
            seen.add(k)
            out.append(r)
    return out


def pct(v):
    try:
        return "%d%%" % round(float(v) * 100)
    except (TypeError, ValueError):
        return "?"


def main():
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--only", default="")
    ap.add_argument("--anims", default="")
    ap.add_argument("--allow-none", action="store_true")
    ap.add_argument("--soak-min", type=int, default=0)
    ap.add_argument("--verdict", default="")
    ap.add_argument("--round", default="1")
    ap.add_argument("logs", nargs="*")
    a = ap.parse_args()
    rows = read(a.logs, a.only, a.anims)
    bad = [r for r in rows if r.get("ok") is False]
    print("arms gate: %d frames measured, %d over a limit" % (len(rows), len(bad)))
    if not rows and not a.allow_none:
        print("  nothing was measured%s%s: no view model was ever drawn, or the capture did not finish; check its setup (imports, links) "
              "and its log" % (" for " + a.only.strip(",") if a.only else "", " / " + a.anims.strip(",") if a.anims else ""))
        return 4
    problems = []
    for r in bad:
        print("  %s %s frame %s (%s): %s" % (r.get("item"), r.get("clip"), r.get("frame"), r.get("how"), r.get("why")))
    if a.soak_min > 0:
        per = OrderedDict()
        for r in rows:
            if r.get("clip") == "swap_soak":
                per[r.get("item")] = per.get(r.get("item"), 0) + 1
        if not per:
            problems.append("no swap_soak frames were measured (need %d swaps)" % a.soak_min)
        for item, n in per.items():
            if n < a.soak_min:
                problems.append("%s swap_soak measured %d swaps (need %d)" % (item, n, a.soak_min))
    for p in problems:
        print("  " + p)
    if not bad and not problems:
        return 0
    if a.verdict:
        write_verdict(a.verdict, a.round, bad, problems)
    return 1


def write_verdict(path, rnd, bad, problems):
    groups = OrderedDict()
    for r in bad:
        k = (str(r.get("item")), str(r.get("clip")))
        w = "slot %s %s" % (r.get("slot") or "?", r.get("weapon") or "?")
        groups.setdefault(k, OrderedDict()).setdefault(w, []).append(r)
    items = []
    for (item, clip), weapons in groups.items():
        defects = []
        for w, rs in weapons.items():
            worst = max(rs, key=lambda r: float(r.get("coverage") or 0))
            defects.append({
                "id": "A%d" % (len(defects) + 1), "severity": "major", "category": "arms-gate", "camera": "first person",
                "frames": [r.get("frame") for r in rs],
                "what": "%s (%d frames; worst: coverage %s, near-plane %s, drift %s)" % (
                    rs[0].get("why"), len(rs), pct(worst.get("coverage")), pct(worst.get("near")), pct(worst.get("drift"))),
                "fix_hint": "the first-person arms/view-model layer is over a fixed arms-gate limit (docs/real-match.md, Arms gate); "
                            "check the arms' scale across weapon swaps and the view model's placement for this weapon"})
        items.append({"item": item, "clip": clip, "pack": "arms gate (deterministic, no judge)", "judge_session": "none (arms gate)",
                      "production_ready": False, "defects": defects, "justification": "arms gate: %d frames over a limit" % sum(len(v) for v in weapons.values())})
    if problems:
        items.append({"item": "swap_soak", "clip": "swap_soak", "pack": "arms gate (deterministic, no judge)", "judge_session": "none (arms gate)",
                      "production_ready": False, "justification": "; ".join(problems),
                      "defects": [{"id": "A1", "severity": "major", "category": "arms-gate", "camera": "first person", "frames": [],
                                   "what": "; ".join(problems), "fix_hint": "the weapon-swap soak did not run its swaps; see the capture log"}]})
    try:
        rnd = int(rnd)
    except ValueError:
        rnd = 1
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump({"round": rnd, "judge_model": "none (arms gate)", "production_ready": False, "arms_gate": True, "items": items}, f, indent=2)
    os.replace(tmp, path)


if __name__ == "__main__":
    sys.exit(main())

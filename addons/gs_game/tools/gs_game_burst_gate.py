#!/usr/bin/env python3
"""The first-person burst gate (docs/real-match.md "The first-person burst"): reads the REALMATCH_BURST lines a real-match capture
printed (qa/gs_game_real_match_burst.gd: after a press of a burst clip, the first-person view at 60 fps) and fails when a burst
has too few frames, spans too little game time to hold a swing, has a gap over two steps or under half of one, or has a one-frame
full-screen flash (its "flash" frames: the mean luminance jumps from both neighbours, qa/gs_game_real_match_burst.gd flashes); and when a burst clip that was filmed
(its REALMATCH_ROUTE line) has no burst at all. Deterministic, no LLM: gs_game_real_match.sh runs it after the capture.
  gs_game_burst_gate.py [--clips knife,...] [--min-frames N] [--min-span S] [--only ,item,] [--anims ,clip,] LOG...
--clips: the burst clips (default knife); each one filmed must have at least one burst. --min-frames (default 30) and --min-span
(seconds of game time from the press to the last frame, default 0.45: a 0.36 s knife swing and its recovery) bound every burst.
Exit: 0 clean (or no burst clip filmed), 1 a burst short or missing, 2 usage."""
import argparse, json, sys

BURST = "REALMATCH_BURST "
ROUTE = "REALMATCH_ROUTE "


def lines(logs, prefix):
    for path in logs:
        try:
            f = open(path, errors="replace")
        except OSError:
            continue
        with f:
            for line in f:
                at = line.find(prefix)
                if at < 0:
                    continue
                try:
                    r = json.loads(line[at + len(prefix):])
                except ValueError:
                    continue
                if isinstance(r, dict):
                    yield r


def is_burst_clip(clip, wanted):
    return "all" in wanted or clip in wanted or ("@" in clip and clip.split("@", 1)[0] in wanted)


def check(bursts, filmed, wanted, min_frames, min_span):
    """Returns (failures, rows): a failure per short burst and per filmed burst clip with none."""
    bad, seen = [], set()
    for r in bursts:
        key = (str(r.get("item", "")), str(r.get("clip", "")))
        seen.add(key)
        frames, span = int(r.get("frames", 0)), float(r.get("span", 0.0))
        saved = int(r.get("saved", frames))
        fps = max(int(r.get("fps", 60)), 1)
        gap = float(r.get("gap_max", 0.0))
        why = []
        if frames < min_frames:
            why.append("%d frames < %d" % (frames, min_frames))
        if saved < frames:
            why.append("%d of %d frames saved" % (saved, frames))
        if span < min_span:
            why.append("span %.3f s < %.3f s" % (span, min_span))
        if gap > 2.0 / fps + 0.0001:
            why.append("a gap of %.4f s (over two %d fps steps)" % (gap, fps))
        flash = r.get("flash") or []
        if flash:
            why.append("a one-frame full-screen flash at frame %s (mean luminance jumps from both neighbours)" % ",".join(str(k) for k in flash))
        low = float(r.get("gap_min", 0.0))
        if int(r.get("frames", 0)) > 1 and low < 0.5 / fps:
            why.append("a gap of %.4f s (under half a %d fps step: a near-duplicate frame)" % (low, fps))
        if why:
            bad.append("%s %s press %s: %s" % (key[0], key[1], r.get("press", "?"), ", ".join(why)))
    for key in filmed:
        if is_burst_clip(key[1], wanted) and key not in seen:
            bad.append("%s %s: a burst clip was filmed with no burst (no press seen, or the burst is off)" % key)
    return bad


def main(argv):
    p = argparse.ArgumentParser(add_help=True)
    p.add_argument("--clips", default="knife")
    p.add_argument("--min-frames", type=int, default=30)
    p.add_argument("--min-span", type=float, default=0.45)
    p.add_argument("--only", default="")
    p.add_argument("--anims", default="")
    p.add_argument("logs", nargs="+")
    a = p.parse_args(argv)
    wanted = {c for c in a.clips.split(",") if c}
    keep = lambda r: (not a.only or ",%s," % r.get("item", "") in a.only) and (not a.anims or ",%s," % r.get("clip", "") in a.anims)
    bursts = [r for r in lines(a.logs, BURST) if keep(r)]
    filmed = []
    for r in lines(a.logs, ROUTE):
        key = (str(r.get("item", "")), str(r.get("clip", "")))
        if keep(r) and key not in filmed:
            filmed.append(key)
    bad = check(bursts, filmed, wanted, a.min_frames, a.min_span)
    print("burst gate: %d bursts, %d failures (clips %s, >= %d frames over >= %.2f s)" % (len(bursts), len(bad), ",".join(sorted(wanted)) or "-",
        a.min_frames, a.min_span))
    for r in bursts:
        print("  %s %s press %s: %s frames, span %.3f s, gaps %.4f-%.4f s, scale %s" % (r.get("item"), r.get("clip"), r.get("press"),
            r.get("frames"), float(r.get("span", 0.0)), float(r.get("gap_min", 0.0)), float(r.get("gap_max", 0.0)), r.get("scale")))
    for b in bad:
        print("  FAIL " + b)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

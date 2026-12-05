#!/usr/bin/env python3
"""The scene matrix: every avatar, weapon and animation a game uses, crossed with the test scenes that capture it.

A game's preset (tools/scene_matrix.preset.json, docs/visual-qa.md#the-scene-matrix) says where its inventory comes from;
the plan logs of its capture scenes (`VISUALQA_PLAN` lines from `--list`, or a scene's own verdict lines) say what is
covered. Writes the manifest (--out) and a coverage report (--report), and exits 1 when something used has no scene.

Exit: 0 everything covered or waived, 1 a pair has no scene or a scene's verdict hit its `forbid`, 2 a bad preset or an inventory source that found nothing.
"""
import argparse
import fnmatch
import glob
import json
import os
import re
import struct
import sys

PLAN_PREFIX = "VISUALQA_PLAN"


class PresetError(Exception):
    pass


# Inventory sources

def _strip(names, src):
    out = []
    for n in names:
        pre, suf = src.get("strip_prefix", ""), src.get("strip_suffix", "")
        if pre and n.startswith(pre):
            n = n[len(pre):]
        if suf and n.endswith(suf):
            n = n[: -len(suf)]
        out.append(n)
    excl = src.get("exclude", [])
    return [n for n in out if not any(fnmatch.fnmatchcase(n, e) for e in excl)]


def _files(root, pattern):
    return sorted(glob.glob(os.path.join(root, pattern), recursive=True))


def _top_level(text, start):
    """The bracketed literal opening at text[start], and its depth-1 string literals with what follows each."""
    close = {"[": "]", "{": "}", "(": ")"}
    depth, i, strings = 0, start, []
    while i < len(text):
        c = text[i]
        if c == "#":
            i = text.find("\n", i)
            if i < 0:
                break
            continue
        if c in "\"'":
            end = i + 1
            while end < len(text) and text[end] != c:
                end += 2 if text[end] == "\\" else 1
            if depth == 1:
                after = text[end + 1:].lstrip()
                strings.append((text[i + 1:end], after[:1]))
            i = end + 1
            continue
        if c in close:
            depth += 1
        elif c in close.values():
            depth -= 1
            if depth == 0:
                return strings
        i += 1
    raise PresetError("unbalanced brackets after offset %d" % start)


def gd_const(root, src):
    """A GDScript const's strings: an array's elements, or a dictionary's keys."""
    path = os.path.join(root, src["file"])
    with open(path, encoding="utf-8") as f:
        text = f.read()
    m = re.search(r"^\s*const\s+%s\b[^=]*:?=\s*(?:PackedStringArray\()?\s*([\[{])" % re.escape(src["name"]), text, re.M)
    if not m:
        raise PresetError("%s: no const %s with a literal array or dictionary" % (src["file"], src["name"]))
    strings = _top_level(text, m.start(1))
    if m.group(1) == "{":
        return [s for s, nxt in strings if nxt == ":"]
    return [s for s, _ in strings]


def _json_walk(node, parts):
    if not parts:
        yield node
        return
    head, rest = parts[0], parts[1:]
    if head == "*":
        kids = node.values() if isinstance(node, dict) else node if isinstance(node, list) else []
        for k in kids:
            yield from _json_walk(k, rest)
    elif isinstance(node, dict) and head in node:
        yield from _json_walk(node[head], rest)


def json_source(root, src):
    """Keys of a dictionary or strings of a list at a dotted path (`*` walks every child); `field` picks a key per element."""
    out = []
    for path in _files(root, src["file"]):
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
        parts = [p for p in src.get("path", "").split(".") if p]
        for node in _json_walk(doc, parts):
            if "field" in src:
                rows = node.values() if isinstance(node, dict) else node if isinstance(node, list) else []
                out.extend(str(r[src["field"]]) for r in rows if isinstance(r, dict) and src["field"] in r)
            elif isinstance(node, dict):
                out.extend(node.keys())
            elif isinstance(node, list):
                out.extend(str(x) for x in node if isinstance(x, (str, int)))
            elif isinstance(node, str):
                out.append(node)
    return out


def _gltf_json(path):
    with open(path, "rb") as f:
        data = f.read()
    if path.endswith(".gltf"):
        return json.loads(data)
    magic, _version, _length = struct.unpack_from("<III", data, 0)
    if magic != 0x46546C67:
        raise PresetError("%s: not a GLB file" % path)
    chunk_len, chunk_type = struct.unpack_from("<II", data, 12)
    if chunk_type != 0x4E4F534A:
        raise PresetError("%s: first GLB chunk is not JSON" % path)
    return json.loads(data[20:20 + chunk_len])


def gltf_animations(root, src):
    out = []
    for path in _files(root, src["glob"]):
        out.extend(a.get("name", "") for a in _gltf_json(path).get("animations", []))
    return [n for n in out if n]


_ANIM_BLOCK = re.compile(r'^\[sub_resource type="Animation"[^\]]*\]\n(.*?)(?=^\[)', re.M | re.S)


def godot_animations(root, src):
    """resource_name of every Animation sub-resource in .tscn/.tres files (an AnimationLibrary or a scene's player)."""
    out = []
    for path in _files(root, src["glob"]):
        with open(path, encoding="utf-8") as f:
            text = f.read() + "\n["
        for block in _ANIM_BLOCK.findall(text):
            m = re.search(r'^resource_name = "([^"]+)"', block, re.M)
            if m:
                out.append(m.group(1))
    return out


def grep_source(root, src):
    """Every match of `pattern` (its first group, else the whole match) in the files of `glob`, in file order; `"case":
    "lower"` lowercases them (an enum's names as clip names)."""
    pattern = re.compile(src["pattern"])
    out = []
    for path in _files(root, src["glob"]):
        with open(path, encoding="utf-8") as f:
            for m in pattern.finditer(f.read()):
                n = m.group(1) if pattern.groups else m.group(0)
                n = n.lower() if src.get("case") == "lower" else n
                if n not in out:
                    out.append(n)
    return out


def glob_source(root, src):
    return [os.path.splitext(os.path.basename(p))[0] for p in _files(root, src["glob"])]


SOURCES = {
    "literal": lambda _root, src: list(src["values"]),
    "glob": glob_source,
    "gd_const": gd_const,
    "json": json_source,
    "gltf_animations": gltf_animations,
    "godot_animations": godot_animations,
    "grep": grep_source,
}


def _subst(src, item):
    return {k: (v.replace("{id}", item) if isinstance(v, str) else v) for k, v in src.items()}


def collect(root, sources, what, item=None):
    """Union of every source in order, de-duplicated; a source that finds nothing is an error unless `optional`."""
    names = []
    for src in sources:
        kind = src.get("from")
        if kind not in SOURCES:
            raise PresetError("%s: unknown source %r (one of %s)" % (what, kind, ", ".join(SOURCES)))
        if item is not None:
            src = _subst(src, item)
        try:
            found = _strip(SOURCES[kind](root, src), src)
        except (OSError, ValueError, KeyError) as e:
            raise PresetError("%s: %s source failed: %s" % (what, kind, e)) from e
        if not found and not src.get("optional", False):
            raise PresetError("%s: %s source %s found nothing" % (what, kind, json.dumps(src, sort_keys=True)))
        for n in found:
            if n not in names:
                names.append(n)
    return names


# Coverage

def read_plans(paths, scenes, violations=None):
    """{(scene item, scene clip): sorted scene names} from plan or verdict lines; a `skip` status covers nothing.

    A scene with `"forbid": {"played": false}` makes any of its rows holding that value a violation (appended to
    `violations` as text) and cover nothing: the clip fell back to idle instead of playing."""
    matchers = [(PLAN_PREFIX, "item", "clip", None, {})]
    for sc in scenes:
        if "prefix" in sc:
            matchers.append((sc["prefix"], sc.get("item_key", "item"), sc.get("clip_key", "clip"), sc["script"], sc.get("forbid", {})))
    covered = {}
    for path in paths:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                for prefix, ik, ck, scene, forbid in matchers:
                    if not line.startswith(prefix + " {"):
                        continue
                    try:
                        row = json.loads(line[len(prefix) + 1:])
                    except ValueError:
                        continue
                    if row.get("status") == "skip" or ik not in row or ck not in row:
                        continue
                    bad = [k for k, v in forbid.items() if k in row and row[k] == v]
                    if bad:
                        if violations is not None:
                            violations.append("%s %s: %s" % (row[ik], row[ck], ", ".join("%s=%s" % (k, json.dumps(row[k])) for k in bad)))
                        continue
                    name = row.get("scene") or scene or os.path.basename(path)
                    name = name.replace("res://", "")
                    covered.setdefault((str(row[ik]), str(row[ck])), set()).add(name)
    return {k: sorted(v) for k, v in covered.items()}


def plan_files(args):
    out = []
    for p in args:
        out.extend(sorted(glob.glob(os.path.join(p, "*.log"))) if os.path.isdir(p) else [p])
    return out


def evidence_for(dirs, scene_item, scene_clip):
    found = []
    for d in dirs:
        base = os.path.join(d, scene_item)
        for name in ("%s.mp4" % scene_clip, "%s_fp_sheet.png" % scene_clip, "%s_tp_sheet.png" % scene_clip):
            if os.path.isfile(os.path.join(base, name)):
                found.append(os.path.join(base, name))
    return found


def build(preset, root, plans, evidence_dirs=()):
    cats = preset.get("categories")
    if not isinstance(cats, dict) or not cats:
        raise PresetError("preset has no categories")
    waivers = preset.get("waive", [])
    for w in waivers:
        if not w.get("why"):
            raise PresetError("waiver %s has no why" % json.dumps(w, sort_keys=True))
    pairs, inventory, used_waivers = [], {}, set()
    for cat in sorted(cats):
        spec = cats[cat]
        items = collect(root, spec.get("items", []), cat + " items")
        shared_clips = None if _per_item(spec.get("clips", [])) else collect(root, spec.get("clips", []), cat + " clips")
        inventory[cat] = {"items": items, "clips": {}}
        tmpl, clip_map = spec.get("scene_item", "{id}"), spec.get("clip_map", {})
        for item in items:
            clips = shared_clips if shared_clips is not None else collect(root, spec["clips"], "%s %s clips" % (cat, item), item)
            inventory[cat]["clips"][item] = clips
            scene_item = tmpl.replace("{id}", item)
            for clip in clips:
                scene_clip = clip_map.get(clip, clip)
                row = {"category": cat, "item": item, "clip": clip, "scene_item": scene_item, "scene_clip": scene_clip,
                       "covered_by": plans.get((scene_item, scene_clip), [])}
                for i, w in enumerate(waivers):
                    if all(fnmatch.fnmatchcase(v, w.get(k, "*")) for k, v in (("category", cat), ("item", item), ("clip", clip))):
                        row["waived"] = w["why"]
                        used_waivers.add(i)
                        break
                if evidence_dirs:
                    row["evidence"] = evidence_for(evidence_dirs, scene_item, scene_clip)
                pairs.append(row)
    known = {(p["scene_item"], p["scene_clip"]) for p in pairs}
    extra = sorted("%s/%s" % k for k in plans if k not in known)
    stale = [w for i, w in enumerate(waivers) if i not in used_waivers]
    return {"game": preset.get("game", ""), "inventory": inventory, "pairs": pairs, "summary": summarize(pairs),
            "scenes": scene_counts(pairs), "uncatalogued": extra, "unused_waivers": stale}


def _per_item(sources):
    return any("{id}" in v for s in sources for v in s.values() if isinstance(v, str))


def summarize(pairs):
    out = {}
    for p in pairs:
        s = out.setdefault(p["category"], {"required": 0, "covered": 0, "waived": 0, "missing": 0})
        s["required"] += 1
        if p["covered_by"]:
            s["covered"] += 1
        elif "waived" in p:
            s["waived"] += 1
        else:
            s["missing"] += 1
    return out


def scene_counts(pairs):
    out = {}
    for p in pairs:
        for s in p["covered_by"]:
            out[s] = out.get(s, 0) + 1
    return dict(sorted(out.items()))


def missing(matrix):
    return [p for p in matrix["pairs"] if not p["covered_by"] and "waived" not in p]


def report(matrix, limit=200):
    lines = ["Scene matrix: %s" % (matrix["game"] or "game"), "",
             "| Category | Required | Covered | Waived | Missing | Coverage |", "| --- | --- | --- | --- | --- | --- |"]
    tot = {"required": 0, "covered": 0, "waived": 0, "missing": 0}
    for cat, s in sorted(matrix["summary"].items()):
        for k in tot:
            tot[k] += s[k]
        lines.append("| %s | %d | %d | %d | %d | %s |" % (cat, s["required"], s["covered"], s["waived"], s["missing"], _pct(s)))
    lines.append("| all | %d | %d | %d | %d | %s |" % (tot["required"], tot["covered"], tot["waived"], tot["missing"], _pct(tot)))
    lines += ["", "Scenes:", ""] + ["- %s: %d pairs" % (s, n) for s, n in matrix["scenes"].items()]
    miss = missing(matrix)
    if miss:
        lines += ["", "Missing (no scene captures these):", ""]
        lines += ["- %s %s %s (scene item %s, clip %s)" % (p["category"], p["item"], p["clip"], p["scene_item"], p["scene_clip"]) for p in miss[:limit]]
        if len(miss) > limit:
            lines.append("- ... and %d more" % (len(miss) - limit))
    waived = [p for p in matrix["pairs"] if "waived" in p and not p["covered_by"]]
    if waived:
        lines += ["", "Waived:", ""] + ["- %s %s %s: %s" % (p["category"], p["item"], p["clip"], p["waived"]) for p in waived[:limit]]
    with_ev = [p for p in matrix["pairs"] if p.get("evidence")]
    if with_ev:
        lines += ["", "Evidence:", ""] + ["- %s %s: %s" % (p["item"], p["clip"], ", ".join(p["evidence"])) for p in with_ev[:limit]]
    if matrix["uncatalogued"]:
        lines += ["", "Captured but not in the inventory (stale scene or a missing source): " + ", ".join(matrix["uncatalogued"][:limit])]
    if matrix["unused_waivers"]:
        lines += ["", "Waivers that match nothing: " + json.dumps(matrix["unused_waivers"], sort_keys=True)]
    return "\n".join(lines) + "\n"


def _pct(s):
    return "%.1f%%" % (100.0 * (s["covered"] + s["waived"]) / s["required"]) if s["required"] else "n/a"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--preset", required=True, help="the game's tools/scene_matrix.preset.json")
    ap.add_argument("--root", default=None, help="the game root its paths are relative to (default: the preset's parent's parent)")
    ap.add_argument("--plans", nargs="*", default=[], help="plan logs, or directories of *.log")
    ap.add_argument("--evidence", nargs="*", default=[], help="visual QA output dirs (<dir>/<item>/<clip>.mp4) to link")
    ap.add_argument("--out", default=None, help="manifest path (default <root>/tools/scene_matrix.json)")
    ap.add_argument("--report", default=None, help="markdown report path (default: stdout only)")
    ap.add_argument("--inventory-only", action="store_true", help="write the manifest and exit 0 without the coverage gate")
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root or os.path.dirname(os.path.dirname(os.path.abspath(a.preset))))
    try:
        with open(a.preset, encoding="utf-8") as f:
            preset = json.load(f)
        forbidden = []
        plans = read_plans(plan_files(a.plans), preset.get("scenes", []), forbidden)
        matrix = build(preset, root, plans, a.evidence)
    except (PresetError, OSError, ValueError) as e:
        print("scene_matrix: %s" % e, file=sys.stderr)
        return 2
    out = a.out or os.path.join(root, "tools", "scene_matrix.json")
    with open(out, "w", encoding="utf-8") as f:
        json.dump(matrix, f, indent=1, sort_keys=True)
        f.write("\n")
    text = report(matrix)
    if a.report:
        with open(a.report, "w", encoding="utf-8") as f:
            f.write(text)
    if forbidden:
        text += "\nForbidden verdicts (the capture fell back, so the pair is not covered):\n\n" + "".join("- %s\n" % v for v in sorted(set(forbidden)))
    sys.stdout.write(text)
    miss = missing(matrix)
    tot = sum(s["required"] for s in matrix["summary"].values())
    print("SCENEMATRIX %s" % json.dumps({"game": matrix["game"], "required": tot, "missing": len(miss), "summary": matrix["summary"]}, sort_keys=True))
    if a.inventory_only:
        return 0
    return 1 if miss or forbidden else 0


if __name__ == "__main__":
    sys.exit(main())

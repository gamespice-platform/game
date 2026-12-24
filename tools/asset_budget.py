#!/usr/bin/env python3
"""Triangle, texture-size, file-size and LOD budgets for the models a set of repositories ships.

  tools/asset_budget.py [--budgets FILE] [--godot DIR] [--repo NAME=DIR ...] [--report] [--lower]

Models are read with rsi_asset_audit's GLB readers. The budgets file names the repositories and folders, a limit per kind
(first `match` on "<repo>/<path>" wins) and `ceilings`: the files that already shipped over their kind's limit, each held at
the size it had. A ceiling is never raised or added by this tool; --lower shrinks or drops the ones a file no longer needs.
`optional` lists repositories whose folders are fetched rather than committed: a missing one is skipped, not failed.
`bytes` is the model plus the images it names by URI; image files are also listed and budgeted on their own.
LOD is `file` (LODn nodes in the model), `import` (Godot generates them), `default` (no .import committed, so Godot's
default, which generates them) or `off`. Exit 1: over budget, or a configured folder is missing.
"""
import argparse
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rsi_asset_audit as audit  # noqa: E402

IMAGES = (".png", ".jpg", ".jpeg", ".webp")
FIELDS = ("tris", "tex", "bytes")


def lod_state(path, levels):
    if levels >= 2:
        return "file"
    try:
        with open(path + ".import", encoding="utf-8") as f:
            return "off" if "meshes/generate_lods=false" in f.read() else "import"
    except FileNotFoundError:
        return "default"


def measure_model(path):
    gltf, binc = audit.read_glb(path)
    inst = audit.mesh_stats(gltf, binc)[0]
    lower = re.compile(r"(^|[_\s.-])lod[_\s.-]?[1-9]\d*$", re.I)
    tris = sum(pm["tris"] for name, pm in inst if not lower.search(name or ""))
    stem = os.path.splitext(os.path.basename(path))[0]
    tex = audit.textures(gltf, binc, os.path.dirname(path), stem)
    size = os.path.getsize(path)
    for img in gltf.get("images", []):
        uri = img.get("uri", "")
        p = os.path.join(os.path.dirname(path), uri)
        if uri and not uri.startswith("data:") and os.path.isfile(p):
            size += os.path.getsize(p)
    return {"tris": tris, "tex": max([max(t["w"], t["h"]) for t in tex] or [0]), "bytes": size,
            "textures": ["%dx%d" % (t["w"], t["h"]) for t in tex], "lod": lod_state(path, audit.rig_facts(gltf)["lods"])}


def measure_image(path):
    with open(path, "rb") as f:
        raw = f.read()
    _fmt, w, h = audit.image_info(raw)
    return {"tex": max(w, h), "bytes": len(raw), "textures": ["%dx%d" % (w, h)]}


def scan(repos, roots):
    found, missing = {}, []
    for repo, dirs in repos.items():
        for sub in dirs:
            top = os.path.join(roots[repo], sub)
            if not os.path.isdir(top):
                missing.append("%s/%s" % (repo, sub))
                continue
            for folder, names, files in os.walk(top):
                names.sort()
                for name in sorted(files):
                    path = os.path.join(folder, name)
                    low = name.lower()
                    key = "%s/%s" % (repo, os.path.relpath(path, roots[repo]).replace(os.sep, "/"))
                    if low.endswith((".glb", ".gltf")):
                        found[key] = measure_model(path)
                    elif low.endswith(IMAGES):
                        found[key] = measure_image(path)
    return found, missing


def kind_of(key, kinds):
    return next((k for k in kinds if re.search(k["match"], key)), None)


def judge(found, cfg):
    """(failures, held): failures break a limit; held are the files still over their kind limit under a ceiling."""
    failures, held = [], []
    for key, m in found.items():
        kind = kind_of(key, cfg["kinds"])
        if kind is None:
            failures.append("%s: no kind matches it" % key)
            continue
        if m.get("lod") == "off" and kind.get("require_lod"):
            failures.append("%s: LOD generation is off and the model has no LOD levels" % key)
        ceiling = cfg.get("ceilings", {}).get(key, {})
        for field in FIELDS:
            limit = kind.get("max_" + field)
            if limit is None or field not in m:
                continue
            allowed = max(limit, ceiling.get(field, 0))
            if m[field] > allowed:
                failures.append("%s: %s %d > %d (%s)" % (key, field, m[field], allowed, kind["name"]))
            elif m[field] > limit:
                held.append("%s: %s %d > %s %d" % (key, field, m[field], kind["name"], limit))
    return failures, held


def lowered(found, cfg):
    out = {}
    for key, ceiling in cfg.get("ceilings", {}).items():
        if key not in found:
            continue
        kind = kind_of(key, cfg["kinds"]) or {}
        kept = {f: min(v, found[key][f]) for f, v in ceiling.items()
                if f in found[key] and found[key][f] > kind.get("max_" + f, 0)}
        if kept:
            out[key] = kept
    return out


def default_godot(repo):
    """The folder that holds the repositories; from a git worktree, the one that holds the main checkout."""
    try:
        with open(os.path.join(repo, ".git"), encoding="utf-8") as f:
            gitdir = f.read().partition("gitdir:")[2].strip()
        if "/.git/worktrees/" in gitdir:
            repo = gitdir.partition("/.git/worktrees/")[0]
    except (IsADirectoryError, FileNotFoundError):
        pass
    return os.path.dirname(repo)


def main(argv=None):
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--budgets", default=os.path.join(here, "asset_budgets.json"))
    ap.add_argument("--godot", default=default_godot(os.path.dirname(here)), help="folder that holds the repositories")
    ap.add_argument("--repo", action="append", default=[], metavar="NAME=DIR", help="read one repository from elsewhere")
    ap.add_argument("--report", action="store_true", help="one tab-separated row per file")
    ap.add_argument("--lower", action="store_true", help="shrink the ceilings to what the files measure now")
    a = ap.parse_args(argv)
    with open(a.budgets, encoding="utf-8") as f:
        cfg = json.load(f)
    roots = {r: os.path.join(a.godot, r) for r in cfg["repos"]}
    roots.update(dict(v.split("=", 1) for v in a.repo))
    found, missing = scan(cfg["repos"], roots)
    if a.report:
        print("file\tkind\ttris\tmax_tex\tbytes\tlod\ttextures")
        for key, m in found.items():
            print("\t".join(str(v) for v in (key, (kind_of(key, cfg["kinds"]) or {}).get("name", "?"), m.get("tris", "-"),
                                             m["tex"], m["bytes"], m.get("lod", "-"), ",".join(m["textures"]) or "-")))
    failures, held = judge(found, cfg)
    for m in missing:
        if m.split("/")[0] in cfg.get("optional", []):
            print("skip   %s: not fetched" % m)
        else:
            failures.append("%s: configured folder is missing" % m)
    if a.lower:
        cfg["ceilings"] = lowered(found, cfg)
        with open(a.budgets, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=1)
            f.write("\n")
    for line in held:
        print("held   " + line)
    for line in failures:
        print("FAIL   " + line)
    print("asset-budget: %d files, %d held over budget, %d failures" % (len(found), len(held), len(failures)))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())

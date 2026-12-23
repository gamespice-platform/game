#!/usr/bin/env python3
"""Makes a project's import complete before a capture renders it, or refuses (docs/visual-qa.md, "A complete import first").

A cold game-fatal-contact tree has ~22k importable files. An import cut short leaves the class cache in place, so the tree
looks imported while thousands of outputs (the weapon pack among them) are missing, and the capture films a match without
weapon models (staging02, 2026-12-23). This tool counts the sources whose outputs are missing, hard-links those another copy
of the same game on this machine already has (only when the source's md5, its import settings and the outputs' md5 all
match), and runs the import until nothing is missing. The tree keeps its .godot, so the next capture starts complete.

  gs_game_import_ready.py [--godot BIN] [--timeout S] [--force] [--check] [--donors DIR,DIR]
    --timeout S   seconds for all import tries together, 0 (default) = none
    --force       import once even when nothing is missing (a stale class cache)
    --check       only count: never links or imports
    --donors      project folders to link from, instead of the same game's copies beside this one and under ~/gpu
Run from the project folder. Exit: 0 complete, 77 outputs are missing (the first ones are named on stderr), 2 bad arguments.
"""
import argparse
import glob
import hashlib
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

ME = "gs_game_import_ready.py"
REFUSED = 77
MARK = ".godot/.capture-import-incomplete"
LOG = ".godot/capture_import.log"
CACHE = ".godot/global_script_class_cache.cfg"
DEST = re.compile(r"^dest_files=\[(.*)\]\s*$", re.M)


def say(text):
    print("%s: %s" % (ME, text), file=sys.stderr, flush=True)


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def outputs(text):
    m = DEST.search(text)
    return re.findall(r'"res://([^"]+)"', m.group(1)) if m else []


def missing():
    """[(source, its outputs)] for every imported source with an output that does not exist, and every .glb never imported (no
    .import file), by Godot's own scan rules (no hidden folders, none with a .gdignore, no nested project) and without the
    sources Godot could not import (valid=false)."""
    out = []
    for d, dirs, files in os.walk(".", followlinks=True):
        if ".gdignore" in files or (d != "." and "project.godot" in files):
            dirs[:] = []
            continue
        dirs[:] = [x for x in dirs if not x.startswith(".")]
        have = set(files)
        for f in files:
            if f.endswith(".glb") and f + ".import" not in have:
                out.append((os.path.normpath(os.path.join(d, f)), []))
            if not f.endswith(".import") or f[:-7] not in have:
                continue
            path = os.path.normpath(os.path.join(d, f))
            text = read(path)
            if re.search(r"^valid=false", text, re.M):
                continue
            dest = outputs(text)
            if any(not os.path.exists(p) for p in dest):
                out.append((path[:-7], dest))
    return out


def md5(paths):
    h = hashlib.md5()
    for p in paths:
        with open(p, "rb") as f:
            for block in iter(lambda: f.read(1 << 20), b""):
                h.update(block)
    return h.hexdigest()


def settings(text):
    """What decides an import's result besides the source: importer, outputs and parameters."""
    head = re.findall(r"^(?:importer|importer_version|dest_files)=.*$", text, re.M)
    return head, text.partition("[params]")[2].strip()


def game_name(folder):
    m = re.search(r'^config/name="(.*)"$', read(os.path.join(folder, "project.godot")), re.M)
    return m.group(1) if m else None


def find_donors():
    name, here = game_name("."), os.path.realpath(".")
    if not name:
        return []
    gpu = os.path.expanduser("~/gpu")
    found = {}
    for pattern in ("../*", gpu + "/ws/*/*", gpu + "/shot/*", gpu + "/godot/*"):
        for d in glob.glob(pattern):
            real = os.path.realpath(d)
            if real != here and real not in found and os.path.isdir(d + "/.godot/imported") and game_name(d) == name:
                found[real] = os.path.getmtime(d + "/.godot/imported")
    return sorted(found, key=found.get, reverse=True)


def link(item, donors):
    """Links one source's outputs from the first donor that imported the same bytes with the same settings."""
    src, dest = item
    stamp = ".godot/imported/%s-%s.md5" % (os.path.basename(src), hashlib.md5(("res://" + src).encode()).hexdigest())
    if not dest or any(not p.startswith(".godot/imported/") for p in dest):
        return False
    mine = want = None
    for donor in donors:
        stamp_text = read(os.path.join(donor, stamp))
        got = dict(re.findall(r'^(source_md5|dest_md5)="([0-9a-f]+)"', stamp_text, re.M))
        theirs = [os.path.join(donor, p) for p in dest]
        if len(got) != 2 or not all(os.path.exists(p) for p in theirs):
            continue
        try:
            if mine is None:
                mine, want = md5([src]), settings(read(src + ".import"))
            if got["source_md5"] != mine or settings(read(os.path.join(donor, src + ".import"))) != want:
                continue
            if md5(theirs) != got["dest_md5"]:
                continue
            for p, q in zip(theirs + [os.path.join(donor, stamp)], dest + [stamp]):
                tmp = "%s.link%d" % (q, os.getpid())
                try:
                    os.link(p, tmp)
                except OSError:
                    subprocess.run(["cp", "--reflink=auto", p, tmp], check=True)
                os.replace(tmp, q)
            return True
        except (OSError, subprocess.CalledProcessError):
            continue
    return False


def main():
    ap = argparse.ArgumentParser(prog=ME)
    ap.add_argument("--godot", default=os.environ.get("GODOT") or "godot")
    ap.add_argument("--timeout", type=int, default=0)
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--donors")
    a = ap.parse_args()
    if not os.path.isfile("project.godot"):
        say("no project.godot in %s" % os.getcwd())
        return 2
    start = time.monotonic()
    miss = missing()
    need = a.force or os.path.exists(MARK) or not os.path.exists(CACHE)
    if not a.check and (miss or need):
        os.makedirs(".godot/imported", exist_ok=True)
        open(MARK, "w").close()
        if miss:
            donors = [os.path.abspath(d) for d in a.donors.split(",") if d] if a.donors is not None else find_donors()
            with ThreadPoolExecutor(4) as pool:
                linked = sum(pool.map(lambda m: link(m, donors), miss))
            say("%d sources lack outputs; linked %d of them from %d other copies of this game (%ds)"
                % (len(miss), linked, len(donors), time.monotonic() - start))
        stalled = 0
        while True:
            left = a.timeout - (time.monotonic() - start) if a.timeout else None
            if left is not None and left <= 0:
                break
            before, t0 = len(miss), time.monotonic()
            with open(LOG, "w") as log:
                try:
                    rc = subprocess.run([a.godot, "--headless", "--path", ".", "--import"], stdin=subprocess.DEVNULL,
                                        stdout=log, stderr=subprocess.STDOUT, timeout=left).returncode
                except subprocess.TimeoutExpired:
                    rc = 124
                except OSError as e:
                    say("cannot run %s: %s" % (a.godot, e))
                    rc = 127
            miss = missing()
            say("import exit %d after %ds: %d sources still lack outputs" % (rc, time.monotonic() - t0, len(miss)))
            if rc == 0 and not miss and os.path.exists(CACHE):
                os.remove(MARK)
                break
            stalled = stalled + 1 if len(miss) >= before else 0
            if rc == 127 or stalled >= 2:
                break
    if miss or os.path.exists(MARK) or not os.path.exists(CACHE):
        # On stdout, for the capture log: the games' own capture scripts look for this line.
        print("VISUALQA_SETUP_FAILED import incomplete: %d sources with no imported output, class cache %s"
              % (len(miss), "present" if os.path.exists(CACHE) else "absent"), flush=True)
    if miss:
        say("ERROR: REFUSED, the import of %s is incomplete: %d sources lack outputs, so models would be missing from every frame%s"
            % (os.path.basename(os.getcwd()), len(miss), "" if a.check else " (log %s; run again to resume it)" % LOG))
        for src, _ in miss[:5]:
            say("  not imported: " + src)
        return REFUSED
    if os.path.exists(MARK) or not os.path.exists(CACHE):
        # Every output is there but no import ended cleanly: the class and uid caches may be old, so nothing is claimed.
        say("ERROR: REFUSED, no import of %s finished cleanly (log %s)" % (os.path.basename(os.getcwd()), LOG))
        return REFUSED
    return 0


if __name__ == "__main__":
    sys.exit(main())

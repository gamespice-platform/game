#!/usr/bin/env python3
"""Folds capture.log's VMCAPTURE/VMSKIP/VMMODEL lines into <out>/manifest.json: one entry per weapon, replaced on recapture.
gs_game_viewmodel_manifest.py <out> <game> [build]: build names the game and native library recorded, on every fresh entry."""
import json
import os
import sys
import time


def fold(log_lines, out, game, old, build=""):
    items = dict(old.get("items", {}))
    fresh = {}
    now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    for line in log_lines:
        if line.startswith("VMCAPTURE "):
            row = json.loads(line[len("VMCAPTURE "):])
            entry = fresh.setdefault(row["item"], {"capturedAt": now, "build": build, "clips": {}, "skipped": {}})
            name = "%s/%s.mp4" % (row["item"], row["clip"])
            if os.path.exists(os.path.join(out, name)):
                entry["clips"][row["clip"]] = {"file": name, "frames": row["frames"], "fps": row["fps"], "peakDb": row["peak_db"]}
        elif line.startswith("VMMODEL "):
            parts = line.split()
            if len(parts) == 3:
                entry = fresh.setdefault(parts[1], {"capturedAt": now, "build": build, "clips": {}, "skipped": {}})
                entry["model"] = parts[2]
        elif line.startswith("VMSKIP "):
            parts = line.rstrip("\n").split(" ", 3)
            if len(parts) == 4:
                entry = fresh.setdefault(parts[1], {"capturedAt": now, "build": build, "clips": {}, "skipped": {}})
                entry["skipped"][parts[2]] = parts[3]
    items.update({k: v for k, v in fresh.items() if v["clips"]})
    return {"game": game, "items": items}


def main():
    out, game = sys.argv[1], sys.argv[2]
    path = os.path.join(out, "manifest.json")
    old = {}
    if os.path.exists(path):
        with open(path) as f:
            old = json.load(f)
    with open(os.path.join(out, "capture.log"), errors="replace") as f:
        data = fold(f, out, game, old, sys.argv[3] if len(sys.argv) > 3 else "")
    with open(path, "w") as f:
        json.dump(data, f, indent=1)
    clips = sum(len(v["clips"]) for v in data["items"].values())
    print("viewmodel manifest: %d weapons, %d clips in %s" % (len(data["items"]), clips, path))


if __name__ == "__main__":
    main()

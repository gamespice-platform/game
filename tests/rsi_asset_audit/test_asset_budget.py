#!/usr/bin/env python3
"""tools/asset_budget.py fails what breaks a limit and holds, never raises, what already shipped over one.

  python3 -m unittest discover tests/rsi_asset_audit
"""
import contextlib
import io
import json
import os
import struct
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import asset_budget  # noqa: E402

def write_glb(path, tris):
    gltf = {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0, "name": "m"}],
            "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1}]}],
            "accessors": [{"count": 3, "type": "VEC3", "componentType": 5126}, {"count": tris * 3, "type": "SCALAR",
                                                                              "componentType": 5125}]}
    body = json.dumps(gltf).encode()
    body += b" " * (-len(body) % 4)
    with open(path, "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, 20 + len(body)) + struct.pack("<I4s", len(body), b"JSON") + body)


def run(*args):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = asset_budget.main(list(args))
    return code, out.getvalue()


class AssetBudget(unittest.TestCase):
    def test_limits_ceilings_and_lods(self):
        tmp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(tmp_dir.cleanup)
        tmp = tmp_dir.name
        os.makedirs(os.path.join(tmp, "game", "assets"))
        model = os.path.join(tmp, "game", "assets", "gun.glb")
        write_glb(model, 200)
        budgets = os.path.join(tmp, "b.json")


        def config(ceilings, repos=None, optional=()):
            with open(budgets, "w", encoding="utf-8") as f:
                json.dump({"repos": repos or {"game": ["assets"]}, "optional": list(optional), "ceilings": ceilings,
                           "kinds": [{"name": "model", "match": r"\.glb$", "max_tris": 100, "require_lod": True}]}, f)

        base = ("--budgets", budgets, "--godot", tmp)
        config({})
        code, out = run(*base)
        self.assertTrue(code == 1 and "tris 200 > 100" in out, "over the kind limit fails")
        config({"game/assets/gun.glb": {"tris": 250}})
        code, out = run(*base)
        self.assertTrue(code == 0 and "1 held over budget, 0 failures" in out, "a shipped file under its ceiling is held")
        run(*base, "--lower")
        with open(budgets, encoding="utf-8") as f:
            self.assertTrue(json.load(f)["ceilings"] == {"game/assets/gun.glb": {"tris": 200}}, "--lower shrinks the ceiling")
        write_glb(model, 201)
        self.assertTrue(run(*base)[0] == 1, "growth past the ceiling fails")
        write_glb(model, 50)
        with open(model + ".import", "w", encoding="utf-8") as f:
            f.write("meshes/generate_lods=false\n")
        config({})
        code, out = run(*base)
        self.assertTrue(code == 1 and "LOD generation is off" in out, "LOD off fails")
        os.remove(model + ".import")
        config({}, {"game": ["assets"], "pack": ["assets"]})
        self.assertTrue(run(*base)[0] == 1, "a missing folder fails")
        config({}, {"game": ["assets"], "pack": ["assets"]}, ["pack"])
        code, out = run(*base)
        self.assertTrue(code == 0 and "skip   pack/assets" in out, "an optional missing folder is skipped")

    def test_shipped_budgets_are_no_looser_than_nightly(self):
        with open(os.path.join(ROOT, "tools", "asset_budgets.json"), encoding="utf-8") as f:
            limits = {k["name"]: k.get("max_tris") for k in json.load(f)["kinds"]}
        # Nightly's rsi-config limits on 2026-12-23; these may go down, never up.
        for name, nightly in (("attachment", 8000), ("weapon-viewmodel", 25000), ("character", 30000),
                              ("first-person-glove", 30000)):
            self.assertLessEqual(limits[name], nightly, name)


if __name__ == "__main__":
    unittest.main()

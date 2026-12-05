#!/usr/bin/env python3
"""The scene matrix reads each inventory source, crosses it with the plan lines, and fails on what no scene covers."""
import contextlib
import importlib.util
import io
import json
import os
import struct
import tempfile
import unittest

_HERE = os.path.dirname(os.path.abspath(__file__))
_SPEC = importlib.util.spec_from_file_location("scene_matrix", os.path.join(_HERE, "gs_game_scene_matrix.py"))
sm = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(sm)

GD = '''extends Node
const BODIES: PackedStringArray = ["fc_body_scout", # the light one
\t"fc_body_heavy"]
const CLIPS := {
\t"idle": [0.0, {"inner": 1}], &"walk": [2.6, {}],
}
'''

TRES = '''[gd_resource type="AnimationLibrary" load_steps=3 format=3]

[sub_resource type="Animation" id="Animation_a"]
resource_name = "draw"
length = 0.5

[sub_resource type="Animation" id="Animation_b"]
resource_name = "fire"

[resource]
_data = {}
'''


def _glb(path, names):
    doc = json.dumps({"asset": {"version": "2.0"}, "animations": [{"name": n} for n in names]}).encode()
    doc += b" " * (-len(doc) % 4)
    with open(path, "wb") as f:
        f.write(struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(doc)))
        f.write(struct.pack("<II", len(doc), 0x4E4F534A))
        f.write(doc)


class SceneMatrix(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        r = self.root = self.tmp.name
        for d in ("game", "weapons", "tools", "anims", "models", "plans"):
            os.makedirs(os.path.join(r, d))
        self._w("game/avatars.gd", GD)
        self._w("anims/rifle.tres", TRES)
        self._w("anims/pistol.tres", TRES.replace('"fire"', '"fire_semi"'))
        for w in ("rifle", "pistol", "fists"):
            self._w("weapons/%s.tres" % w, "")
        _glb(os.path.join(r, "models", "zombie.glb"), ["shamble", "attack"])
        self._w("loadout.json", json.dumps({"classes": {"a": {"weapons": ["rifle"]}, "b": {"weapons": ["pistol", "rifle"]}}}))
        self.preset = {
            "game": "demo",
            "categories": {
                "avatar": {"items": [{"from": "gd_const", "file": "game/avatars.gd", "name": "BODIES", "strip_prefix": "fc_body_"}],
                           "clips": [{"from": "gd_const", "file": "game/avatars.gd", "name": "CLIPS"}], "scene_item": "avatar_{id}"},
                "weapon": {"items": [{"from": "glob", "glob": "weapons/*.tres", "exclude": ["fists"]}],
                           "clips": [{"from": "godot_animations", "glob": "anims/{id}.tres"}], "clip_map": {"fire_semi": "fire"}},
                "npc": {"items": [{"from": "literal", "values": ["zombie"]}],
                        "clips": [{"from": "gltf_animations", "glob": "models/{id}.glb"}]},
            },
            "scenes": [{"script": "tools/visual_qa.gd"}, {"script": "tools/anim_review.gd", "list": False, "prefix": "ANIMREVIEW", "item_key": "weapon", "clip_key": "anim"}],
            "waive": [{"category": "npc", "item": "zombie", "clip": "attack", "why": "lands with the horde lane, item zz-horde-1"}],
        }

    def tearDown(self):
        self.tmp.cleanup()

    def _w(self, rel, text):
        with open(os.path.join(self.root, rel), "w", encoding="utf-8") as f:
            f.write(text)

    def _plan(self, lines):
        self._w("plans/run.log", "\n".join(lines) + "\n")

    def _run(self, *extra):
        self._w("tools/scene_matrix.preset.json", json.dumps(self.preset))
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            rc = sm.main(["--preset", os.path.join(self.root, "tools/scene_matrix.preset.json"), "--plans", os.path.join(self.root, "plans"), *extra])
        manifest = None
        path = os.path.join(self.root, "tools", "scene_matrix.json")
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                manifest = json.load(f)
        return rc, manifest, out.getvalue()

    def _plan_line(self, item, clip):
        return "VISUALQA_PLAN " + json.dumps({"scene": "res://tools/visual_qa.gd", "item": item, "clip": clip})

    def test_sources(self):
        self._plan([])
        rc, m, _ = self._run("--inventory-only")
        self.assertEqual(rc, 0)
        self.assertEqual(m["inventory"]["avatar"]["items"], ["scout", "heavy"])
        self.assertEqual(m["inventory"]["avatar"]["clips"]["scout"], ["idle", "walk"])
        self.assertEqual(m["inventory"]["weapon"]["items"], ["pistol", "rifle"])
        self.assertEqual(m["inventory"]["weapon"]["clips"]["pistol"], ["draw", "fire_semi"])
        self.assertEqual(m["inventory"]["npc"]["clips"]["zombie"], ["shamble", "attack"])

    def test_json_source(self):
        self.preset["categories"]["weapon"]["items"] = [{"from": "json", "file": "loadout.json", "path": "classes.*.weapons"}]
        self._plan([])
        _, m, _ = self._run("--inventory-only")
        self.assertEqual(m["inventory"]["weapon"]["items"], ["rifle", "pistol"])

    def test_grep_source(self):
        self._w("game/brain.gd", "func f():\n\tanim = Anim.RUN\n\tif x: anim = Anim.STRIKE_DOWN\n\tanim = Anim.RUN\n")
        self.preset["categories"]["npc"]["clips"] = [
            {"from": "grep", "glob": "game/brain.gd", "pattern": r"Anim\.([A-Z_]+)", "case": "lower"},
            {"from": "grep", "glob": "game/{id}_brain.gd", "pattern": "Anim", "optional": True}]
        self._plan([])
        _, m, _ = self._run("--inventory-only")
        self.assertEqual(m["inventory"]["npc"]["clips"]["zombie"], ["run", "strike_down"])

    def test_gate(self):
        lines = [self._plan_line("avatar_" + a, c) for a in ("scout", "heavy") for c in ("idle", "walk")]
        lines += ['ANIMREVIEW {"weapon": "rifle", "anim": "draw", "pass": true}', 'ANIMREVIEW {"weapon": "rifle", "anim": "fire", "pass": false}',
                  'ANIMREVIEW {"weapon": "pistol", "anim": "draw", "status": "skip", "why": "no clip"}',
                  self._plan_line("pistol", "fire"), self._plan_line("zombie", "shamble"), self._plan_line("ghost", "idle")]
        self._plan(lines)
        rc, m, text = self._run()
        self.assertEqual(rc, 1, "pistol draw was skipped, so it has no scene")
        self.assertEqual(m["summary"]["weapon"], {"required": 4, "covered": 3, "waived": 0, "missing": 1})
        self.assertEqual(m["summary"]["npc"], {"required": 2, "covered": 1, "waived": 1, "missing": 0})
        self.assertEqual(m["summary"]["avatar"]["covered"], 4)
        self.assertIn("weapon pistol draw", text)
        self.assertEqual(m["uncatalogued"], ["ghost/idle"])
        rifle_fire = [p for p in m["pairs"] if p["item"] == "rifle" and p["clip"] == "fire"][0]
        self.assertEqual(rifle_fire["covered_by"], ["tools/anim_review.gd"])
        lines.append(self._plan_line("pistol", "draw"))
        self._plan(lines)
        rc, _, text = self._run()
        self.assertEqual(rc, 0, text)
        self.assertIn('SCENEMATRIX {"game": "demo"', text)

    def test_forbid_fell_back(self):
        self.preset["scenes"][1]["forbid"] = {"played": False}
        lines = [self._plan_line("avatar_" + a, c) for a in ("scout", "heavy") for c in ("idle", "walk")]
        lines += ['ANIMREVIEW {"weapon": "rifle", "anim": "draw", "played": true}', 'ANIMREVIEW {"weapon": "rifle", "anim": "fire", "played": false}',
                  self._plan_line("pistol", "fire"), self._plan_line("pistol", "draw"), self._plan_line("zombie", "shamble")]
        self._plan(lines)
        rc, m, text = self._run()
        self.assertEqual(rc, 1, text)
        self.assertIn("Forbidden verdicts", text)
        self.assertIn("rifle fire: played=false", text)
        rifle_fire = [p for p in m["pairs"] if p["item"] == "rifle" and p["clip"] == "fire"][0]
        self.assertEqual(rifle_fire["covered_by"], [], "a clip that fell back to idle covers nothing")
        lines[5] = 'ANIMREVIEW {"weapon": "rifle", "anim": "fire", "played": true}'
        self._plan(lines)
        rc, _, text = self._run()
        self.assertEqual(rc, 0, text)

    def test_empty_source_is_an_error(self):
        self.preset["categories"]["weapon"]["items"] = [{"from": "glob", "glob": "nowhere/*.tres"}]
        self._plan([])
        rc, _, _ = self._run()
        self.assertEqual(rc, 2, "an inventory source that finds nothing must not pass as zero required pairs")
        self.preset["categories"]["weapon"]["items"].append({"from": "literal", "values": ["rifle"]})
        self.preset["categories"]["weapon"]["items"][0]["optional"] = True
        rc, m, _ = self._run("--inventory-only")
        self.assertEqual((rc, m["inventory"]["weapon"]["items"]), (0, ["rifle"]))

    def test_waiver_needs_a_why(self):
        self.preset["waive"][0]["why"] = ""
        self._plan([])
        rc, _, _ = self._run()
        self.assertEqual(rc, 2)

    def test_evidence(self):
        os.makedirs(os.path.join(self.root, "clips", "avatar_scout"))
        self._w("clips/avatar_scout/walk.mp4", "x")
        self._plan([])
        _, m, text = self._run("--inventory-only", "--evidence", os.path.join(self.root, "clips"))
        walk = [p for p in m["pairs"] if p["scene_item"] == "avatar_scout" and p["clip"] == "walk"][0]
        self.assertEqual([os.path.basename(e) for e in walk["evidence"]], ["walk.mp4"])
        self.assertIn("Evidence:", text)


if __name__ == "__main__":
    unittest.main()

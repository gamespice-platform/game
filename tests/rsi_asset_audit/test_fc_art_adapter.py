"""fc-art adapter (tools/rsi_adapters/fc_art.py): applies only to a pack with aw_weapon_art.gd.
Run: python3 -m unittest discover tests/rsi_asset_audit"""
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "tools"))
from rsi_adapters import fc_art  # noqa: E402

ART = '\t&"pistol": {"model": "pistol", "reload": {"style": "pistol"}, "mag_node": "mag"},\n'


class FcArtAdapter(unittest.TestCase):
    def test_pack_without_art_table_is_skipped(self):
        with tempfile.TemporaryDirectory() as root:
            os.makedirs(os.path.join(root, "addons", "zee_gs_weapons"))
            src = {"root": root, "addon": "addons/zee_gs_weapons"}
            self.assertIsNone(fc_art.context(src))
            rec = {"kind": "weapon", "animations": [], "flags": []}
            fc_art.check(src, rec, os.path.join(root, "pistol.glb"), None, None)
            self.assertEqual(rec, {"kind": "weapon", "animations": [], "flags": []})

    def test_missing_addon_dir_is_skipped(self):
        with tempfile.TemporaryDirectory() as root:
            self.assertIsNone(fc_art.context({"root": root, "addon": "addons/nope"}))

    def test_pack_with_art_table_reads_rows(self):
        with tempfile.TemporaryDirectory() as root:
            addon = os.path.join(root, "addons", "fc_weapons")
            os.makedirs(addon)
            with open(os.path.join(addon, "aw_weapon_art.gd"), "w", encoding="utf-8") as f:
                f.write("const ART := {\n" + ART + "}\n")
            ctx = fc_art.context({"root": root, "addon": "addons/fc_weapons"})
            self.assertEqual(ctx["rows"]["pistol"], {"style": "pistol", "mag_node": "mag", "round": ""})

    def _pack(self, root, art, styles='&"magazine", &"launcher", &"cylinder", &"generic"', keys=True):
        addon = os.path.join(root, "addons", "fc_weapons")
        os.makedirs(os.path.join(addon, "view"))
        open(os.path.join(addon, "aw_weapon_art.gd"), "w", encoding="utf-8").write("const ART := {\n" + art + "}\n")
        open(os.path.join(addon, "view", "aw_reload_sequence.gd"), "w", encoding="utf-8").write("const STYLES: Array[StringName] = [%s]\n" % styles)
        body = "const DRAW_KEYS := [\n\t[0.0, Vector3.ZERO],\n\t[1.0, Vector3.ZERO],\n]\nconst INSPECT_KEYS := [\n\t[0.0, Vector3.ZERO],\n\t[1.0, Vector3.ZERO],\n]\n" if keys else ""
        open(os.path.join(addon, "view", "aw_weapon_pose_keys.gd"), "w", encoding="utf-8").write(body)
        return {"root": root, "addon": "addons/fc_weapons"}

    def _run(self, src, stem):
        rec = {"kind": "weapon", "animations": [], "flags": []}
        fc_art.check(src, rec, os.path.join(src["root"], stem + ".glb"), fc_art.context(src), None)
        return rec

    def test_clips_are_credited_from_authored_tables_not_a_word_in_any_gd(self):
        art = '\t&"pistol": {"model": "pistol", "reload": {"style": "magazine"}},\n'
        with tempfile.TemporaryDirectory() as root:
            src = self._pack(root, art, keys=False)
            # a stray "inspect" word anywhere in the addon used to credit every model
            open(os.path.join(root, "addons", "fc_weapons", "x.gd"), "w").write('func inspect(): pass\n"draw"\n')
            names = {a["name"] for a in self._run(src, "pistol")["animations"]}
            self.assertNotIn("inspect", names)
            self.assertNotIn("draw", names)
            self.assertIn("reload", names)

    def test_authored_tables_credit_draw_and_inspect(self):
        art = '\t&"pistol": {"model": "pistol", "reload": {"style": "magazine"}},\n'
        with tempfile.TemporaryDirectory() as root:
            names = {a["name"] for a in self._run(self._pack(root, art), "pistol")["animations"]}
            self.assertTrue({"draw", "inspect", "reload", "reload_empty", "fire"} <= names)

    def test_rocket_launcher_on_the_shared_break_open_is_an_error_and_has_no_reload(self):
        art = '\t&"launcher": {"model": "rocket_launcher", "reload": {"style": "launcher", "round": "rocket"}},\n'
        with tempfile.TemporaryDirectory() as root:
            rec = self._run(self._pack(root, art), "rocket_launcher")
            self.assertIn("RELOAD_STYLE_MISMATCH", [f["code"] for f in rec["flags"]])
            self.assertNotIn("reload", {a["name"] for a in rec["animations"]})


if __name__ == "__main__":
    unittest.main()

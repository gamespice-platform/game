"""LOWPOLY_FP (tools/rsi_asset_audit.py kind_flags): chunky low-poly held weapons fail, dense ones pass.
Calibration: the old Polyy LMG (6,711 tris over 1.05 m = 6,040/m2) must fail; the M60 (55,878 / 1.10 m) must not.
Run: python3 -m unittest discover tests/rsi_asset_audit"""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "tools"))
import rsi_asset_audit as A  # noqa: E402


def rec(kind, tris, longest):
    return {"kind": kind, "model": {"glb": "x.glb", "tris": tris, "materials": 3, "bbox": [0.1, 0.2, longest], "lods": 0, "skins": 0, "bones": 0},
            "textures": [], "animations": []}


def codes(r):
    return [f["code"] for f in A.kind_flags(r, {}, "default")]


class LowPolyFp(unittest.TestCase):
    def test_old_lmg_fails(self):
        self.assertIn("LOWPOLY_FP", codes(rec("weapon", 6711, 1.05)))

    def test_high_poly_passes(self):
        self.assertNotIn("LOWPOLY_FP", codes(rec("weapon", 55878, 1.10)))
        self.assertNotIn("LOWPOLY_FP", codes(rec("weapon", 18952, 1.05)))

    def test_not_weapons_or_small_parts(self):
        self.assertNotIn("LOWPOLY_FP", codes(rec("prop", 2688, 1.0)))
        self.assertNotIn("LOWPOLY_FP", codes(rec("weapon", 3944, 0.02)))

    def test_failure_is_an_error(self):
        r = A.finish({**rec("weapon", 6711, 1.05), "flags": A.kind_flags(rec("weapon", 6711, 1.05), {}, "default")})
        self.assertFalse(r["pass"])


if __name__ == "__main__":
    unittest.main()

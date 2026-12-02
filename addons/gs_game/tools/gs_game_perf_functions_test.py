#!/usr/bin/env python3
"""python3 gs_game_perf_functions_test.py"""
import unittest

import gs_game_perf_functions as m


class MergeTest(unittest.TestCase):
    def test_scales_and_shares(self):
        normal = {"frame": {"ms": {"avg": 5.0}}}
        fn = {"frame": {"ms": {"avg": 10.0}}, "script": {"top_functions": [
            {"name": "a", "path": "res://a.gd:1", "self_ms_per_frame": 3.0},
            {"name": "b", "path": "res://b.gd:2", "self_ms_per_frame": 1.0}]}}
        out = m.merge(normal, fn, 1)["functions"]
        self.assertEqual(len(out["top"]), 1)
        self.assertAlmostEqual(out["release_scale"], 0.5)
        self.assertAlmostEqual(out["top"][0]["release_ms_per_frame"], 1.5)
        self.assertAlmostEqual(out["top"][0]["share_pct"], 75.0)

    def test_no_rows_fails(self):
        with self.assertRaises(ValueError):
            m.merge({}, {"script": {}}, 5)


if __name__ == "__main__":
    unittest.main()
